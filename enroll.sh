#!/usr/bin/env bash
# enroll.sh REPO: send a private repo's CI to this Mac.
# Uses your own gh login for the repo variable, so the runner token needs no extra rights.
set -euo pipefail
ROOT=$(cd "$(dirname "$0")" && pwd)
# shellcheck source=lib.sh
. "$ROOT/lib.sh"
require_owner
[ $# -eq 1 ] && [[ "$1" =~ ^[A-Za-z0-9._-]+$ ]] || die "usage: enroll.sh REPO"
repo="$1"

is_private "$repo" || die "$repo is not confirmed private. Public repos never run here."
api GET "/repos/$OWNER/$repo/actions/runners" >/dev/null || die "the runner token does not cover $repo"
kill -0 "$(cat "$STATE_DIR/supervisor.pid" 2>/dev/null)" 2>/dev/null || die "the supervisor is not running"
switched=0
names=$(gh api "repos/$OWNER/$repo/contents/.github/workflows" --jq '.[].name | @uri')
for name in $names; do # encoded, so no spaces or wildcards
  body=$(gh api -H 'Accept: application/vnd.github.raw' "repos/$OWNER/$repo/contents/.github/workflows/$name" | tr "[:upper:]" "[:lower:]")
  # A label is never followed by a slash, so a folder such as apps/Self-Hosted/web does not count.
  case "${body//self-hosted\//}" in *self-hosted*) die "$name asks for a self-hosted runner itself, so jobs could land on the wrong one" ;; esac
  case "$body" in *ci_runs_on*) echo "uses the switch: $name"; switched=1 ;; esac
done
[ "$switched" -eq 1 ] || die "no workflow in $repo reads CI_RUNS_ON, see README"

mkdir -p "$CONFIG_DIR"
enrolled_repos | awk -v r="$repo" '$0 == r { found = 1 } END { exit !found }' || echo "$repo" >>"$REPOS_FILE"
gh variable set CI_RUNS_ON --repo "$OWNER/$repo" --body "\"$LABEL\""
echo "$repo now runs on this Mac. Undo: unenroll.sh $repo"
