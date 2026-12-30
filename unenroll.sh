#!/usr/bin/env bash
# unenroll.sh REPO: send a repo's CI back to GitHub's runners.
set -euo pipefail
ROOT=$(cd "$(dirname "$0")" && pwd)
# shellcheck source=lib.sh
. "$ROOT/lib.sh"
require_owner
[ $# -eq 1 ] || die "usage: unenroll.sh REPO"

# The variable goes first. If that fails the repo stays enrolled, so no job is stranded.
names=$(gh variable list --repo "$OWNER/$1" --json name --jq '.[].name')
if awk '$0 == "CI_RUNS_ON" { found = 1 } END { exit !found }' <<<"$names"; then
  gh variable delete CI_RUNS_ON --repo "$OWNER/$1"
fi
left=$(enrolled_repos | awk -v r="$1" '$0 != r')
printf '%s\n' "$left" >"$REPOS_FILE"
echo "$1 is back on GitHub's runners. Jobs already queued for this Mac need a re-run."
