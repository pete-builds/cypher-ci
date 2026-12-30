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
trap 'vm_down "$build" || true' EXIT
trap 'exit 143' TERM INT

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

if local_vms | awk -v vm="$target" '$0 == vm { found = 1 } END { exit !found }'; then
  tart delete "$target"
fi
tart rename "$build" "$target"
mkdir -p "$STATE_DIR"
date '+%Y-%m-%d' >"$STATE_DIR/image-built"
log "$target built"
