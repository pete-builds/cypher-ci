#!/usr/bin/env bash
# The daemon. Finds queued jobs on enrolled repos and starts run-job.sh for each,
# up to SLOTS at a time. SUPERVISOR_ONCE=1 does one pass and waits (tests).
set -euo pipefail
ROOT=$(cd "$(dirname "$0")" && pwd)
# shellcheck source=lib.sh
. "$ROOT/lib.sh"
require_owner
mkdir -p "$STATE_DIR/cooldown"
LOCK="$STATE_DIR/supervisor.pid"

if [ -f "$LOCK" ] && kill -0 "$(cat "$LOCK")" 2>/dev/null; then
  die "already running as pid $(cat "$LOCK")"
fi
echo $$ >"$LOCK"

shutdown() {
  local slot
  trap - EXIT
  trap '' TERM INT
  for slot in $(seq 1 "$SLOTS"); do
    [ -z "${pids[$slot]:-}" ] || kill "${pids[$slot]}" 2>/dev/null || true
  done
  wait || true
  rm -f "$LOCK" "$STATE_DIR"/slot-*
}
pids=()
trap shutdown EXIT
trap 'exit 0' TERM INT

# Only this daemon makes ci-job-* VMs, so any that exist now are from a crash.
rm -f "$STATE_DIR"/slot-*
for vm in $(local_vms); do
  case "$vm" in ci-job-*) log "removing leftover $vm"; vm_down "$vm" || true ;; esac
done

# Free the slots whose worker ended. A failure pauses that repo and alerts once.
reap() {
  local slot repo job
  for slot in $(seq 1 "$SLOTS"); do
    [ -n "${pids[$slot]:-}" ] || continue
    ! kill -0 "${pids[$slot]}" 2>/dev/null || continue
    read -r repo job <"$STATE_DIR/slot-$slot"
    if ! wait "${pids[$slot]}"; then
      date +%s >"$STATE_DIR/cooldown/$repo"
      alert "$repo job $job failed on the runner side, pausing that repo ${COOLDOWN_SECONDS}s"
    fi
    pids[slot]=""
    rm -f "$STATE_DIR/slot-$slot"
  done
}

cooling() {
  local since
  [ -f "$STATE_DIR/cooldown/$1" ] || return 1
  since=$(cat "$STATE_DIR/cooldown/$1")
  [ $(($(date +%s) - since)) -lt "$COOLDOWN_SECONDS" ]
}

claimed() { cat "$STATE_DIR"/slot-* 2>/dev/null | awk -v want="$1 $2" '$0 == want { found = 1 } END { exit !found }'; }

free_slot() {
  local slot
  for slot in $(seq 1 "$SLOTS"); do
    [ -n "${pids[$slot]:-}" ] || { echo "$slot"; return 0; }
  done
  return 1
}

api_failures=0
scan() {
  local repo jobs job slot
  for repo in $(enrolled_repos); do
    ! cooling "$repo" || continue
    if ! jobs=$(queued_jobs "$repo"); then
      api_failures=$((api_failures + 1))
      [ "$api_failures" -ne 10 ] || alert "10 GitHub reads in a row failed, jobs are not starting"
      continue
    fi
    api_failures=0
    for job in $jobs; do
      ! claimed "$repo" "$job" || continue
      slot=$(free_slot) || return 0
      echo "$repo $job" >"$STATE_DIR/slot-$slot"
      "$ROOT/run-job.sh" "$repo" "$job" "$slot" </dev/null &
      pids[slot]=$!
    done
  done
}

log "supervisor started, $SLOTS slots"
while :; do
  reap
  scan
  if [ "${SUPERVISOR_ONCE:-}" = 1 ]; then
    while cat "$STATE_DIR"/slot-* >/dev/null 2>&1; do sleep 1; reap; done
    exit 0
  fi
  sleep "$POLL_SECONDS"
done
