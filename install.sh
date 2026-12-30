#!/usr/bin/env bash
# install.sh --check  report what is missing, change nothing
# install.sh          the same checks, then load the launchd jobs
set -euo pipefail
ROOT=$(cd "$(dirname "$0")" && pwd)
# shellcheck source=lib.sh
. "$ROOT/lib.sh"

missing=0
need() { # need LABEL COMMAND...
  local label="$1"
  shift
  if "$@" >/dev/null 2>&1; then echo "ok       $label"; else echo "MISSING  $label"; missing=1; fi
}
has_golden() { local_vms | awk -v vm="$GOLDEN" '$0 == vm { found = 1 } END { exit !found }'; }

need "tart, jq and gh" command -v tart jq gh
need "softnet, setuid root (softnet-root-setup.sh)" test -u /usr/local/bin/softnet
need "OWNER in $CONFIG_DIR/config.sh" test -n "$OWNER"
need "BLOCKED_TARGETS in config.sh" test -n "$BLOCKED_TARGETS"
need "ALERT_CMD in config.sh" test -x "$ALERT_CMD"
need "runner token in the keychain ($KEYCHAIN_ITEM)" security find-generic-password -s "$KEYCHAIN_ITEM"
need "golden image (build-image.sh)" has_golden
[ "$missing" -eq 0 ] || die "fix the MISSING lines first"
[ "${1:-}" != --check ] || exit 0

agents="$HOME/Library/LaunchAgents"
mkdir -p "$agents" "$STATE_DIR"
write_plist() { # write_plist LABEL SCRIPT EXTRA_XML
  cat >"$agents/$1.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>Label</key><string>$1</string>
  <key>ProgramArguments</key><array><string>/bin/bash</string><string>$ROOT/$2</string></array>
  <key>StandardOutPath</key><string>$STATE_DIR/$1.log</string>
  <key>StandardErrorPath</key><string>$STATE_DIR/$1.log</string>
  <key>ExitTimeOut</key><integer>60</integer>
  $3
</dict></plist>
PLIST
  plutil -lint "$agents/$1.plist"
  launchctl bootout "gui/$(id -u)/$1" 2>/dev/null || true
  launchctl bootstrap "gui/$(id -u)" "$agents/$1.plist"
}
write_plist cypher-ci.supervisor supervisor.sh '<key>RunAtLoad</key><true/><key>KeepAlive</key><true/>'
write_plist cypher-ci.image build-image.sh \
  '<key>StartCalendarInterval</key><dict><key>Weekday</key><integer>0</integer><key>Hour</key><integer>4</integer></dict>'

# launchd can accept a job and never start it, so look for the process itself.
sleep 5
kill -0 "$(cat "$STATE_DIR/supervisor.pid" 2>/dev/null)" 2>/dev/null ||
  die "launchd took the job but the supervisor is not running, see $STATE_DIR/cypher-ci.supervisor.log"
echo "supervisor is running"
