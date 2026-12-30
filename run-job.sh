#!/usr/bin/env bash
# run-job.sh REPO JOB_ID SLOT: one throwaway VM, one GitHub job, then delete the VM.
# Exits 0 when the runner finished, whatever the job's own result was.
set -euo pipefail
ROOT=$(cd "$(dirname "$0")" && pwd)
# shellcheck source=lib.sh
. "$ROOT/lib.sh"
require_owner

repo="$1" job="$2" slot="$3"
vm="ci-job-$slot-$job"
runner_id=""
runners="/repos/$OWNER/$repo/actions/runners"

cleanup() {
  trap - EXIT
  trap '' TERM INT
  vm_down "$vm" || true
  # A finished single-use runner is already gone, so a failure here is normal.
  [ -z "$runner_id" ] || api DELETE "$runners/$runner_id" >/dev/null 2>&1 || true
}
trap cleanup EXIT
trap 'exit 143' TERM INT

is_private "$repo" || die "$repo is not confirmed private, refusing to run its code"
free_gb=$(df -g "$HOME" | awk 'NR == 2 { print $4 }')
[ "$free_gb" -ge "$MIN_FREE_GB" ] || die "only ${free_gb} GB free, need $MIN_FREE_GB"

vm_up "$vm" || die "VM did not start"
vm_isolated "$vm" >&2 || die "network isolation check failed, no job was started"

request=$(jq -nc --arg name "cypher-$slot-$job" \
  '{name: $name, runner_group_id: 1, labels: ["self-hosted", "cypher", "linux", "arm64"]}')
response=$(api POST "$runners/generate-jitconfig" "$request") || die "GitHub refused a runner for $repo"
runner_id=$(jq -er '.runner.id' <<<"$response") || die "no runner id in GitHub's answer"
jit=$(jq -er '.encoded_jit_config' <<<"$response") || die "no runner config in GitHub's answer"

# The single-use config goes in on stdin, so it never shows in this Mac's ps.
# shellcheck disable=SC2016
printf '%s\n' "$jit" | tart exec -i "$vm" bash -c \
  'IFS= read -r jit; cd /opt/actions-runner && exec ./run.sh --jitconfig "$jit"' >&2 &
runner_pid=$!
log "$repo job $job: runner started in $vm"

started=$SECONDS
idle_check=$IDLE_TIMEOUT
while kill -0 "$runner_pid" 2>/dev/null; do
  sleep "$JOB_POLL_SECONDS"
  age=$((SECONDS - started))
  [ "$age" -lt "$JOB_TIMEOUT" ] || die "$repo job $job passed the ${JOB_TIMEOUT}s limit"
  if [ "$age" -ge "$idle_check" ]; then
    idle_check=$((age + IDLE_TIMEOUT))
    # Cancelled before pickup, or a sibling runner took it: do not hold the slot.
    # Remove the runner first, so GitHub cannot hand it a job while the VM goes away.
    if state=$(api GET "$runners/$runner_id" 2>/dev/null) &&
      jq -e '.busy == false' >/dev/null <<<"$state" &&
      api DELETE "$runners/$runner_id" >/dev/null 2>&1; then
      runner_id=""
      log "$repo job $job: nothing to run, slot released"
      exit 0
    fi
  fi
done
wait "$runner_pid" || die "$repo job $job: the runner stopped with an error"
log "$repo job $job: finished"
