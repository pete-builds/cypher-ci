#!/usr/bin/env bash
# Builds the golden image from a pinned Ubuntu base. Safe to rerun: the old image
# stays in place until the new one has booted and passed its checks.
set -euo pipefail
ROOT=$(cd "$(dirname "$0")" && pwd)
# shellcheck source=lib.sh
. "$ROOT/lib.sh"

BASE="ghcr.io/cirruslabs/ubuntu@sha256:9e9d40768b0ebc54a2f63077bfd248c69c9f9bf0246539aa3d8668f5d0b35723"
target="$GOLDEN"
build="ci-build"
old="$GOLDEN-swap" # this script's own name for the previous image during a swap

# Puts the previous image back if a swap was cut short, in this run or an earlier one.
# Fails if Tart cannot list VMs: then nothing may be deleted.
restore() {
  local target_state=0 old_state=0
  vm_exists "$target" || target_state=$?
  vm_exists "$old" || old_state=$?
  if [ "$target_state" -eq 2 ] || [ "$old_state" -eq 2 ]; then
    alert "cannot list VMs, so the image was left alone"
    return 1
  fi
  if [ "$target_state" -eq 1 ] && [ "$old_state" -eq 0 ]; then tart rename "$old" "$target"; fi
}
trap 'restore || true; vm_down "$build" || true' EXIT
trap 'exit 143' TERM INT

restore
vm_down "$build"
GOLDEN="$BASE"
vm_up "$build" || die "base image did not boot"

# Copied in first: apt reads stdin and would eat a script piped to bash.
tart exec -i "$build" tee /tmp/provision.sh <"$ROOT/guest/provision.sh" >/dev/null
tart exec "$build" sudo bash /tmp/provision.sh </dev/null || die "provisioning failed"
# sudo: this login began before provisioning added the docker group.
tart exec "$build" sudo docker info >/dev/null </dev/null || die "docker does not work in the new image"
vm_isolated "$build" || die "the new image is not isolated"

# Every clone must get its own identity.
tart exec "$build" sudo sh -c \
  'rm -f /tmp/provision.sh /etc/ssh/ssh_host_*; cloud-init clean --logs; truncate -s 0 /etc/machine-id; sync' </dev/null
tart stop --timeout 60 "$build"

restore
vm_down "$old"
if vm_exists "$target"; then tart rename "$target" "$old"; fi
tart rename "$build" "$target"
vm_down "$old"
mkdir -p "$STATE_DIR"
date '+%Y-%m-%d' >"$STATE_DIR/image-built"
log "$target built"
