#!/usr/bin/env bash
# apply-patches.sh must never leave a tree that silently differs from our patches.
set -euo pipefail
tool=$(cd "$(dirname "$0")" && pwd)/apply-patches.sh
t=$(mktemp -d); trap 'rm -rf "$t"' EXIT
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@t
g() { git -C "$t/repo" "$@"; }
commit() { echo "$1" >> "$t/repo/$2"; g add "$2"; g commit -qm "$1"; }
git init -q "$t/repo"; commit base file; base=$(g rev-parse HEAD)
commit one a; commit two b
g format-patch -q -o "$t/patches" "$base"; g reset -q --hard "$base"
fail=0
run() { bash "$tool" "$t/repo" "$base" "$t/patches" >/dev/null 2>&1; }
ok()  { run || { echo "FAIL: $1" >&2; fail=1; }; }
no()  { ! run || { echo "FAIL: accepted $1" >&2; fail=1; }; }
ok "a clean checkout is not patched"
ok "an already patched checkout is rejected"
g switch -q --detach "$base"; no "a checkout that is not on lagos"
g switch -q lagos; g reset -q --hard HEAD~1; no "a branch missing the last patch"
g am -q "$t/patches"/0002*; ok "the completed branch is rejected"
sed -i 's/^+one$/+changed/' "$t/patches"/0001*; no "a patch edited after it was applied"
[ $fail = 0 ] && echo "PASS: apply-patches"
exit $fail
