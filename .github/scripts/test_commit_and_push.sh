#!/usr/bin/env bash
# Tests for commit_and_push.sh against throwaway local repositories. Run: bash .github/scripts/test_commit_and_push.sh
set -uo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
SCRIPT="$HERE/commit_and_push.sh"
ROOT="$(mktemp -d "${TMPDIR:-/tmp}/cap-test.XXXXXX")"
export PUSH_RETRY_SLEEP=0
fails=0

ok()   { echo "PASS  $1"; }
bad()  { echo "FAIL  $1"; fails=$((fails + 1)); }
check() { if eval "$2"; then ok "$1"; else bad "$1"; fi; }

new_origin() {   # new_origin <name>: bare origin with one commit holding two workflows' data files
  git init -q --bare -b main "$ROOT/$1.git"
  git clone -q "$ROOT/$1.git" "$ROOT/$1-seed" 2>/dev/null
  ( cd "$ROOT/$1-seed" && git config user.name seed && git config user.email s@x &&
    mkdir -p tracker && echo "db v1" > tracker/ps5.db && echo "prices v1" > prices.db &&
    git add -A && git commit -qm base && git push -q origin HEAD:main )
}
clone() { git clone -q "$ROOT/$1.git" "$ROOT/$2" 2>/dev/null; ( cd "$ROOT/$2" && git config user.name "$2" && git config user.email "$2@x" ); }
remote_file() { git -C "$ROOT/$1.git" show "main:$2" 2>/dev/null; }

# 1. the production bug: another workflow pushes while this one is working
new_origin race; clone race ps5; clone race price
( cd "$ROOT/price" && echo "prices v2" > prices.db && git add -f prices.db && git commit -qm price && git push -q origin HEAD:main )
( cd "$ROOT/ps5" && echo "db v2" > tracker/ps5.db && "$SCRIPT" "Update PS5" tracker/ps5.db ) >/dev/null 2>&1
check "push succeeds after another workflow pushed first" '[ $? -eq 0 ]'
check "  both workflows' data end up on main" '[ "$(remote_file race tracker/ps5.db)" = "db v2" ] && [ "$(remote_file race prices.db)" = "prices v2" ]'
check "  history stays linear (3 commits, no merge commit)" '[ "$(git -C "$ROOT/race.git" rev-list --count main)" = 3 ] && [ -z "$(git -C "$ROOT/race.git" rev-list --merges main)" ]'

# 2. nothing changed: no commit, success
new_origin clean; clone clean ps5c
( cd "$ROOT/ps5c" && "$SCRIPT" "Update PS5" tracker/ps5.db ) >/dev/null 2>&1
check "unchanged files: succeeds without committing" '[ $? -eq 0 ] && [ "$(git -C "$ROOT/clean.git" rev-list --count main)" = 1 ]'

# 3. a one-off rejection (a hook refuses the first push only): the retry succeeds
new_origin flaky; clone flaky ps5f
cat > "$ROOT/flaky.git/hooks/pre-receive" <<HOOK
#!/bin/sh
if [ ! -f "$ROOT/flaky-seen" ]; then touch "$ROOT/flaky-seen"; echo "simulated rejection" >&2; exit 1; fi
HOOK
chmod +x "$ROOT/flaky.git/hooks/pre-receive"
( cd "$ROOT/ps5f" && echo "db v2" > tracker/ps5.db && "$SCRIPT" "Update PS5" tracker/ps5.db ) >/dev/null 2>&1
check "a rejected first push is retried and succeeds" '[ $? -eq 0 ] && [ "$(remote_file flaky tracker/ps5.db)" = "db v2" ]'

# 4. a real conflict (two runs changed the same file): fail cleanly, overwrite nothing
new_origin conflict; clone conflict a; clone conflict b
( cd "$ROOT/b" && echo "db from b" > tracker/ps5.db && git add -f tracker/ps5.db && git commit -qm b && git push -q origin HEAD:main )
( cd "$ROOT/a" && echo "db from a" > tracker/ps5.db && PUSH_TRIES=2 "$SCRIPT" "Update PS5" tracker/ps5.db ) >/dev/null 2>&1
rc=$?
check "a true conflict fails (exit 1) after the retries" '[ $rc -eq 1 ]'
check "  and does not overwrite the other run's data" '[ "$(remote_file conflict tracker/ps5.db)" = "db from b" ]'
check "  and leaves no rebase half-done" '[ ! -d "$ROOT/a/.git/rebase-merge" ] && [ ! -d "$ROOT/a/.git/rebase-apply" ]'

# 5. git-ignored data files are still saved (the workflow force-adds them)
new_origin ignored; clone ignored ps5i
( cd "$ROOT/ps5i" && echo "*.db" > .gitignore && echo "db v2" > tracker/ps5.db && "$SCRIPT" "Update PS5" tracker/ps5.db ) >/dev/null 2>&1
check "files matched by .gitignore are still saved" '[ $? -eq 0 ] && [ "$(remote_file ignored tracker/ps5.db)" = "db v2" ]'

rm -rf "$ROOT"
[ "$fails" -eq 0 ] && echo "all passed" || { echo "$fails failed"; exit 1; }
