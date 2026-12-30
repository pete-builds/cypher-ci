#!/usr/bin/env bash
# What the runner is doing now. Reads only.
set -euo pipefail
ROOT=$(cd "$(dirname "$0")" && pwd)
# shellcheck source=lib.sh
. "$ROOT/lib.sh"

if kill -0 "$(cat "$STATE_DIR/supervisor.pid" 2>/dev/null)" 2>/dev/null; then
  echo "supervisor: running"
else
  echo "supervisor: NOT RUNNING"
fi
echo "image built: $(cat "$STATE_DIR/image-built" 2>/dev/null || echo unknown)"
echo "enrolled: $(enrolled_repos | tr '\n' ' ')"
for slot in "$STATE_DIR"/slot-*; do
  [ ! -f "$slot" ] || echo "$(basename "$slot"): $(cat "$slot")"
done
echo "job VMs: $(local_vms | awk '/^ci-job-/ { n++ } END { print n + 0 }')"
have=$(awk -F= '/^RUNNER_VERSION=/ { print $2 }' "$ROOT/guest/provision.sh")
latest=$(curl -fsS --max-time 10 https://api.github.com/repos/actions/runner/releases/latest | jq -r '.tag_name | ltrimstr("v")') || latest=unknown
echo "GitHub runner: pinned $have, latest $latest"
echo "last lines:"
tail -n 10 "$STATE_DIR/cypher-ci.supervisor.log" 2>/dev/null || echo "  no log yet"
