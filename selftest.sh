#!/usr/bin/env bash
# Boots a real VM and proves it is isolated. Each claim has a control that shows the
# check can fail. Do not enroll a repo unless this passes.
set -euo pipefail
ROOT=$(cd "$(dirname "$0")" && pwd)
# shellcheck source=lib.sh
. "$ROOT/lib.sh"
vm="ci-selftest"
trap 'vm_down "$vm" || true' EXIT
trap 'exit 143' TERM INT
pass() { echo "PASS $*"; }

[ -n "$BLOCKED_TARGETS" ] || die "BLOCKED_TARGETS is empty, so there is nothing to prove"
# Control: a target that is down looks the same as a blocked one.
while read -r host port; do
  [ -n "$host" ] || continue
  nc -z -G 4 "$host" "$port" >/dev/null 2>&1 || die "$host:$port is not reachable from this Mac, pick a live target"
done <<<"127.0.0.1 22
$BLOCKED_TARGETS"
pass "every target answers this Mac"

vm_down "$vm"
vm_up "$vm" || die "VM did not boot"
pass "VM boots"
vm_isolated "$vm" || die "the guest reached something it must not"
pass "guest reaches GitHub, but not this Mac or the private targets"
if tart exec -i "$vm" bash -s -- github.com 443 blocked <"$ROOT/guest/net-probe.sh"; then
  die "control: the probe passed on a wrong expectation"
fi
pass "control: the probe can fail"
[ -z "$(tart exec "$vm" ip -6 route show default </dev/null)" ] || die "the guest has an IPv6 route, which is not tested"
pass "no IPv6 way out"
# shellcheck disable=SC2016
tart exec "$vm" sh -c '! mount | grep virtiofs && [ ! -e /Users ] && [ -z "$SSH_AUTH_SOCK" ]' </dev/null ||
  die "the guest sees host files or an SSH agent"
pass "no host files, no SSH agent"
tart exec "$vm" docker info >/dev/null </dev/null || die "docker does not work"
pass "docker works"
vm_down "$vm" || die "the VM was not deleted"
pass "VM deleted"
