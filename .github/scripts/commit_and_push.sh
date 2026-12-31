#!/usr/bin/env bash
# Commit data files and push them to the current branch, even if another workflow pushed to
# the branch in the meantime. Several workflows in this repo save their data to main, and
# GitHub can start their scheduled runs at the same moment (it holds scheduled runs back under
# load), so a plain `git push` is sometimes rejected with "fetch first".
#
#   commit_and_push.sh "<commit message>" <file>...
#
# Stages the files (force-added, they may be git-ignored), does nothing if they are unchanged,
# otherwise commits, then retries `git pull --rebase` + `git push` with growing pauses. The
# workflows touch different files, so the rebase is normally clean; if it ever conflicts (two
# runs of the same workflow at once) it gives up with an error instead of overwriting anything.
# Needs git user.name / user.email set. PUSH_TRIES and PUSH_RETRY_SLEEP (seconds) tune it.
set -uo pipefail

msg="${1:?commit message required}"
shift
[ "$#" -gt 0 ] || { echo "no files given" >&2; exit 2; }

git add -f -- "$@"
if git diff --cached --quiet; then
  echo "Nothing to save"
  exit 0
fi
git commit -q -m "$msg"

branch="$(git rev-parse --abbrev-ref HEAD)"
tries="${PUSH_TRIES:-5}"
for attempt in $(seq 1 "$tries"); do
  if git pull --rebase -q origin "$branch" && git push -q origin "HEAD:$branch"; then
    echo "Saved (attempt $attempt)"
    exit 0
  fi
  echo "::warning::Push attempt $attempt of $tries failed (the branch probably moved); retrying"
  git rebase --abort 2>/dev/null || true
  sleep $(( attempt * ${PUSH_RETRY_SLEEP:-5} ))
done
echo "::error::Could not push after $tries attempts"
exit 1
