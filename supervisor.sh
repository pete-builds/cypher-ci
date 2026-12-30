#!/usr/bin/env bash
# The daemon. Finds queued jobs on enrolled repos and starts run-job.sh for each,
# up to SLOTS at a time. SUPERVISOR_ONCE=1 does one pass and waits (tests).
set -euo pipefail
ROOT=$(cd "$(dirname "$0")" && pwd)
# shellcheck source=lib.sh
. "$ROOT/lib.sh"
require_owner
mkdir -p "$STATE_DIR/cooldown" "$STATE_DIR/failures"
PIDFILE="$STATE_DIR/supervisor.pid"

# The kernel drops this lock when the process ends, so it cannot go stale. Workers
# close fd 9, or one that outlives a crash would keep the lock.
exec 9>"$STATE_DIR/supervisor.lock"
lockf -s -t 0 9 || die "another supervisor is running"
echo $$ >"$PIDFILE"

shutdown() {
  local slot
  trap - EXIT
  trap '' TERM INT
  for slot in $(seq 1 "$SLOTS"); do
    [ -z "${pids[$slot]:-}" ] || kill "${pids[$slot]}" 2>/dev/null || true
  done
  wait || true
  rm -f "$PIDFILE" "$STATE_DIR"/slot-*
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

scan() {
  local repo jobs job slot failures
  for repo in $(enrolled_repos); do
    ! cooling "$repo" || continue
    if ! jobs=$(queued_jobs "$repo"); then
      failures=$(($(cat "$STATE_DIR/failures/$repo" 2>/dev/null || echo 0) + 1))
      echo "$failures" >"$STATE_DIR/failures/$repo"
      [ "$failures" -ne 10 ] || alert "cannot read $repo from GitHub, 10 tries in a row. Its jobs are not starting"
      continue
    fi
    rm -f "$STATE_DIR/failures/$repo"
    for job in $jobs; do
      ! claimed "$repo" "$job" || continue
      slot=$(free_slot) || return 0
      echo "$repo $job" >"$STATE_DIR/slot-$slot"
      "$ROOT/run-job.sh" "$repo" "$job" "$slot" </dev/null 9>&- &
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
