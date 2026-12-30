#!/usr/bin/env bash
# One-time root step: sudo bash softnet-root-setup.sh /path/to/softnet
# Installs softnet 0.26.0 setuid root in a root-owned directory, so Tart can create
# the isolated network. Also shortens the DHCP lease to 600s, because one-job VMs
# would use up the address pool.
set -euo pipefail
want=2ea5572268f814317bc3944d1352032f1f4dafe00bfe453eefc64e9dc32627a3
[ "$(id -u)" -eq 0 ] || { echo "run with sudo" >&2; exit 1; }
[ $# -eq 1 ] || { echo "usage: softnet-root-setup.sh /path/to/softnet" >&2; exit 1; }

# Copy first, then hash the root-owned copy: the source could change in between.
install -d -o root -g wheel -m 755 /usr/local/bin
new=/usr/local/bin/.softnet.new
trap 'rm -f "$new"' EXIT
install -o root -g wheel -m 700 "$1" "$new"
got=$(shasum -a 256 "$new" | cut -d' ' -f1)
[ "$got" = "$want" ] || { echo "softnet hash is $got, want $want. Not installed." >&2; exit 1; }
chmod 4755 "$new"
mv -f "$new" /usr/local/bin/softnet

defaults write /Library/Preferences/SystemConfiguration/com.apple.InternetSharing.default.plist \
  bootpd -dict-add DHCPLeaseTimeSecs -int 600
ls -l /usr/local/bin/softnet
