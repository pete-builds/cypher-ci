#!/usr/bin/env bash
# net-probe.sh HOST PORT open|blocked ...
# Tries each TCP target and exits 1 if any differs from what is expected.
# HOST may be GATEWAY: the host side of the guest's own network.
[ $# -gt 0 ] && [ $(($# % 3)) -eq 0 ] || { echo "usage: HOST PORT open|blocked ..." >&2; exit 2; }

probe() {
  local host="$1" got=blocked
  if [ "$host" = GATEWAY ]; then
    host=$(ip route | awk '/^default/ { print $3; exit }')
    [ -n "$host" ] || { echo "WRONG no default gateway"; return 1; }
  fi
  ! timeout 4 bash -c "</dev/tcp/$host/$2" 2>/dev/null </dev/null || got=open
  [ "$got" = "$3" ] && { echo "ok    $1:$2 $got"; return 0; }
  echo "WRONG $1:$2 is $got, want $3"
  return 1
}

pids=""
while [ $# -gt 0 ]; do
  probe "$1" "$2" "$3" &
  pids="$pids $!"
  shift 3
done
bad=0
for pid in $pids; do wait "$pid" || bad=1; done
exit "$bad"
