#!/usr/bin/env bash
# Shared settings and helpers. Sourced by the other scripts, never run.
# shellcheck disable=SC2034  # the settings are used by the scripts that source this
# Runs on macOS bash 3.2. Local values go in $CONFIG_DIR/config.sh, never in this repo.

# Appended, not prepended, so the tests can put stubs first.
export PATH="$PATH:$HOME/.local/bin:/usr/local/bin:/opt/homebrew/bin"

CONFIG_DIR="${CYPHER_CI_CONFIG:-$HOME/.config/cypher-ci}"
STATE_DIR="${CYPHER_CI_STATE:-$HOME/.local/state/cypher-ci}"
REPOS_FILE="$CONFIG_DIR/repos"

OWNER=""
GOLDEN="ci-golden"
KEYCHAIN_ITEM="cypher-ci-pat"
SLOTS=2
VM_CPU=4
VM_MEMORY=6144
MIN_FREE_GB=30
POLL_SECONDS=30
JOB_POLL_SECONDS=5
BOOT_TIMEOUT=120
IDLE_TIMEOUT=180
JOB_TIMEOUT=3600
COOLDOWN_SECONDS=300
BLOCKED_TARGETS=""   # "host port" pairs, one per line, that no guest may reach
ALERT_CMD=""         # a program that takes the message as its one argument

# shellcheck source=/dev/null
[ ! -f "$CONFIG_DIR/config.sh" ] || . "$CONFIG_DIR/config.sh"

log() { printf '%s %s\n' "$(date '+%Y-%m-%dT%H:%M:%S%z')" "$*" >&2; }
die() { log "ERROR: $*"; exit 1; }

alert() {
  log "ALERT: $*"
  [ -z "$ALERT_CMD" ] || "$ALERT_CMD" "cypher-ci: $*" >/dev/null 2>&1 </dev/null || log "alert was not delivered"
}

require_owner() { [ -n "$OWNER" ] || die "set OWNER in $CONFIG_DIR/config.sh"; }

# api METHOD PATH [JSON]. The token reaches curl on stdin, so it never shows in ps.
api() {
  local token
  token=$(security find-generic-password -s "$KEYCHAIN_ITEM" -w 2>/dev/null) || {
    log "cannot read $KEYCHAIN_ITEM from the keychain"
    return 1
  }
  printf 'header = "Authorization: Bearer %s"\n' "$token" |
    curl -fsS --max-time 30 -K - -X "$1" \
      -H 'Accept: application/vnd.github+json' -H 'X-GitHub-Api-Version: 2022-11-28' \
      ${3:+--data "$3"} "https://api.github.com$2"
}

# Public repos accept pull requests from strangers, so their code must never run here.
is_private() {
  local info
  info=$(api GET "/repos/$OWNER/$1") || return 1
  jq -e '.private == true' >/dev/null <<<"$info"
}

enrolled_repos() { [ ! -f "$REPOS_FILE" ] || grep -E '^[A-Za-z0-9._-]+$' "$REPOS_FILE" || true; }

# IDs of queued jobs in repo $1 that only this runner's labels can satisfy.
queued_jobs() {
  local status runs run jobs
  for status in queued in_progress; do
    runs=$(api GET "/repos/$OWNER/$1/actions/runs?status=$status&per_page=50") || return 1
    for run in $(jq -r '.workflow_runs[].id' <<<"$runs"); do
      jobs=$(api GET "/repos/$OWNER/$1/actions/runs/$run/jobs?per_page=100") || return 1
      jq -r '.jobs[] | select(.status == "queued") | (.labels | map(ascii_downcase)) as $l
        | select(($l | index("cypher")) != null and ($l | index("self-hosted")) != null)
        | select(($l - ["self-hosted", "cypher", "linux", "arm64"]) == []) | .id' <<<"$jobs"
    done
  done
}

local_vms() { tart list --source local --quiet; }

# vm_up NAME: clone, boot on the isolated network, wait for the guest agent.
# Plain softnet leaves this Mac reachable through the gateway, so @host is blocked
# too, except DNS and DHCP.
vm_up() {
  local pid waited=0
  tart clone "$GOLDEN" "$1" || return 1
  tart set "$1" --cpu "$VM_CPU" --memory "$VM_MEMORY" --random-mac || return 1
  tart run --no-graphics --no-audio --no-clipboard \
    --net-softnet-block="out @host" \
    --net-softnet-allow="out proto udp @host port 53,out proto udp @host port 67:68" \
    "$1" >/dev/null 2>&1 </dev/null &
  pid=$!
  until tart exec "$1" true >/dev/null 2>&1 </dev/null; do
    kill -0 "$pid" 2>/dev/null || { log "$1 stopped while booting"; return 1; }
    [ "$waited" -lt "$BOOT_TIMEOUT" ] || { log "$1 did not boot in ${BOOT_TIMEOUT}s"; return 1; }
    sleep 2
    waited=$((waited + 2))
  done
}

vm_down() {
  tart stop --timeout 5 "$1" >/dev/null 2>&1 || true
  tart delete "$1" >/dev/null 2>&1 || true
  if local_vms | awk -v vm="$1" '$0 == vm { found = 1 } END { exit !found }'; then
    alert "could not delete VM $1"
    return 1
  fi
}

# vm_isolated NAME: true only if the guest reaches GitHub and nothing private.
vm_isolated() {
  local host port
  set -- "$1" GATEWAY 22 blocked GATEWAY 5900 blocked github.com 443 open
  while read -r host port; do
    [ -z "$host" ] || set -- "$@" "$host" "$port" blocked
  done <<<"$BLOCKED_TARGETS"
  local vm="$1"
  shift
  tart exec -i "$vm" bash -s -- "$@" <"$ROOT/guest/net-probe.sh"
}
