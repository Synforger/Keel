#!/usr/bin/env bash
# Tests lib/take_in.py: taking the upstream into a checkout another tab has half-written work in. Each shape is made in
# a throwaway repo with its remote beside it, and what was uncommitted (files, index, stash list) is compared before
# and after.
#
#   bash .tooling/tests/test-take-in.sh
set -uo pipefail

TAKE_IN="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)/lib/take_in.py"
T="$(mktemp -d)"
trap 'rm -rf "${T}"' EXIT
pass=0
fail=0

# the throwaway repos read none of this machine's git config (hooks, signing, identity)
export GIT_CONFIG_GLOBAL="${T}/gitconfig" GIT_CONFIG_NOSYSTEM=1
printf '[user]\n\tname = t\n\temail = t@example.invalid\n' >"${GIT_CONFIG_GLOBAL}"

check() { # <what> <command...>
    local what="$1"
    shift
    if "$@"; then pass=$((pass + 1)); else fail=$((fail + 1)); echo "FAIL: ${what}"; echo "${out}"; fi
}

A=""
B=""
n=0
# a repo (A, the shared checkout) and another machine's clone of its remote (B)
fresh() {
    n=$((n + 1))
    A="${T}/${n}/here"
    B="${T}/${n}/there"
    git init -q -b main "${A}"
    printf 'app\n' >"${A}/app.txt"
    printf 'doc\n' >"${A}/doc.txt"
    git -C "${A}" add -A
    git -C "${A}" commit -qm first
    git clone -q --bare "${A}" "${T}/${n}/remote.git"
    git -C "${A}" remote add origin "${T}/${n}/remote.git"
    git -C "${A}" fetch -q origin
    git -C "${A}" branch -q --set-upstream-to=origin/main
    git clone -q "${T}/${n}/remote.git" "${B}"
}
there() { # <file> <text>: the other machine commits and pushes
    printf '%s\n' "$2" >"${B}/$1"
    git -C "${B}" add -- "$1"
    git -C "${B}" commit -qm there -- "$1"
    git -C "${B}" push -q origin HEAD:main
}
here() { # <file> <text>: a commit of this checkout that is not pushed
    printf '%s\n' "$2" >"${A}/$1"
    git -C "${A}" add -- "$1"
    git -C "${A}" commit -qm here -- "$1"
}
# what another tab has not committed: the status, the text of each file it names, the index and the stashes
held() {
    local entry
    git -C "${A}" status --porcelain --untracked-files=all
    git -C "${A}" status --porcelain --untracked-files=all | while read -r _ entry; do
        echo "== ${entry}"
        cat "${A}/${entry}" 2>/dev/null
    done
    git -C "${A}" diff --cached
    git -C "${A}" stash list
}
head_of() { git -C "$1" rev-parse HEAD; }
take() {
    out="$(python3 "${TAKE_IN}" "${A}" "$@" 2>&1)"
    code=$?
}
out=""
last() { [ "$(tail -n 1 <<<"${out}")" = "$1" ]; }
merging() { git -C "${A}" rev-parse -q --verify MERGE_HEAD >/dev/null; }

# 1. half-written work that nothing coming in lies on
fresh
printf 'draft\n' >"${A}/doc.txt"
printf 'new\n' >"${A}/note.txt"
there app.txt v2
before="$(held)"
take
check "work beside what comes in: taken in" eval '[ "${code}" -eq 0 ] && [ "$(cat "${A}/app.txt")" = v2 ]'
check "work beside what comes in: untouched" [ "$(held)" = "${before}" ]
take
check "nothing new: exit 0 and silent" eval '[ "${code}" -eq 0 ] && [ -z "${out}" ]'

# 2. half-written work on a file coming in
fresh
printf 'draft\n' >"${A}/app.txt"
there app.txt v2
before="$(held)"
was="$(head_of "${A}")"
take
check "work on a file coming in: refused, the file named" \
    eval '[ "${code}" -eq 1 ] && last "take-in: merge-refused: app.txt"'
check "work on a file coming in: untouched" eval '[ "$(held)" = "${before}" ] && [ "$(head_of "${A}")" = "${was}" ]'

# 3. two lines of history that do not conflict
fresh
here doc.txt mine
there app.txt v2
take
check "diverged without a conflict: merged" \
    eval '[ "${code}" -eq 0 ] && [ "$(cat "${A}/app.txt")" = v2 ] && [ "$(cat "${A}/doc.txt")" = mine ]'
check "diverged without a conflict: a merge commit, nothing left over" \
    eval 'git -C "${A}" rev-parse -q --verify "HEAD^2" >/dev/null && [ -z "$(git -C "${A}" status --porcelain)" ]'

# 4. two lines of history that conflict
fresh
here app.txt mine
printf 'draft\n' >"${A}/doc.txt"
there app.txt theirs
before="$(held)"
was="$(head_of "${A}")"
take
check "diverged with a conflict: the file named" eval '[ "${code}" -eq 1 ] && last "take-in: merge-conflict: app.txt"'
check "diverged with a conflict: the tree and the index are as before" \
    eval '[ "$(held)" = "${before}" ] && [ "$(head_of "${A}")" = "${was}" ] && [ "$(cat "${A}/app.txt")" = mine ]'
check "diverged with a conflict: no merge left in progress" eval '! merging'

# 5. two lines of history, with half-written work beside them
fresh
here note.txt mine
printf 'draft\n' >"${A}/doc.txt"
printf 'untracked\n' >"${A}/other.txt"
there app.txt v2
before="$(held)"
take
check "diverged beside work: merged" eval '[ "${code}" -eq 0 ] && [ "$(cat "${A}/app.txt")" = v2 ]'
check "diverged beside work: untouched" [ "$(held)" = "${before}" ]

# 6. right after another tab's git add
fresh
printf 'staged\n' >"${A}/doc.txt"
git -C "${A}" add -- doc.txt
there app.txt v2
before="$(held)"
take
check "staged, fast-forward: taken in and still staged" eval '[ "${code}" -eq 0 ] && [ "$(held)" = "${before}" ]'
fresh
here note.txt mine
printf 'staged\n' >"${A}/doc.txt"
git -C "${A}" add -- doc.txt
there app.txt v2
before="$(held)"
take
check "staged, diverged: refused, the staged file named" \
    eval '[ "${code}" -eq 1 ] && last "take-in: merge-refused: doc.txt"'
check "staged, diverged: untouched" [ "$(held)" = "${before}" ]

# git's own merge would write a file back that was deleted and not committed
fresh
rm "${A}/app.txt"
there app.txt v2
before="$(held)"
take
check "a deleted file is not written again" \
    eval '[ "${code}" -eq 1 ] && [ ! -e "${A}/app.txt" ] && [ "$(held)" = "${before}" ]'

# somebody's own merge in progress is left to them
fresh
git -C "${A}" checkout -q -b side
here doc.txt side
git -C "${A}" checkout -q main
here doc.txt trunk
git -C "${A}" merge -q side >/dev/null 2>&1
printf 'half resolved\n' >"${A}/doc.txt"
there app.txt v2
before="$(held)"
take
check "a merge in progress: refused" eval '[ "${code}" -eq 1 ] && last "take-in: merge-refused: doc.txt"'
check "a merge in progress: still there, untouched" eval 'merging && [ "$(held)" = "${before}" ]'

# a remote that does not answer
fresh
git -C "${A}" remote set-url origin "${T}/nowhere.git"
take
check "a fetch that fails is named" eval '[ "${code}" -eq 1 ] && grep -q "^take-in: fetch-failed: " <<<"${out}"'
take --fetched
check "--fetched does not fetch" [ "${code}" -eq 0 ]

echo "test-take-in: ${pass} passed, ${fail} failed"
[ "${fail}" -eq 0 ]
