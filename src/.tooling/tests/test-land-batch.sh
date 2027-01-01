#!/bin/bash
# test-land-batch.sh - land_batch.py lands finished branches with one run of the checks, leaves out only what conflicts
# or is red, names two halves that are red only together, carries on after being cut off, and pushes nothing on a dry
# run. gh and pr-land are stand-ins (helpers/land_batch_fakes.py); git is real, over a bare repository in a temp folder.
# One FAIL line per broken case.
set -u
TOOLING="$(cd "$(dirname "$0")/.." && pwd)"
WORK="$(cd -P "$(mktemp -d)" && pwd)"
trap 'rm -rf "${WORK}"' EXIT
fails=0
cases=0
check() {   # check <name> <exit code of the condition>
    cases=$((cases + 1))
    [ "$2" -eq 0 ] || { echo "FAIL $1"; fails=$((fails + 1)); [ -f "${WORK}/out" ] && sed 's/^/    /' "${WORK}/out"; }
}

# this machine's git settings and hooks stay out, and the command's temp worktrees land inside WORK
export GIT_CONFIG_GLOBAL="${WORK}/gitconfig" GIT_CONFIG_NOSYSTEM=1 TMPDIR="${WORK}/tmp"
printf '[user]\n\tname = t\n\temail = t@example.invalid\n' > "${GIT_CONFIG_GLOBAL}"
mkdir -p "${TMPDIR}"

# the command under test beside a pr-land of the test's own: it calls the one next to it
mkdir -p "${WORK}/tool/work" "${WORK}/tool/lib"
cp "${TOOLING}/work/land_batch.py" "${WORK}/tool/work/"
cp "${TOOLING}/lib/batch_settle.py" "${TOOLING}/lib/batch_store.py" "${TOOLING}/lib/expectation_change.py" "${WORK}/tool/lib/"
FAKES="${TOOLING}/tests/helpers/land_batch_fakes.py"
printf '#!/bin/bash\nexec python3 "%s" land "$@"\n' "${FAKES}" > "${WORK}/tool/work/pr-land.sh"
printf '#!/bin/bash\nexec python3 "%s" gh "$@"\n' "${FAKES}" > "${WORK}/gh"
chmod +x "${WORK}/gh"
export PR_LAND_GH="${WORK}/gh"

scene() {   # scene <name>: a fresh origin with develop and a clone of it as the current folder; the scene keeps its calls
    SCENE="${WORK}/$1"
    mkdir -p "${SCENE}/state"
    export FAKE_STATE="${SCENE}/state" FAKE_ORIGIN="${WORK}/origin.git"
    cd "${WORK}" || exit 2
    rm -rf "${WORK}/repo" "${WORK}/origin.git"
    git init -q --bare -b develop "${WORK}/origin.git"
    git clone -q "${WORK}/origin.git" "${WORK}/repo" 2>/dev/null
    cd "${WORK}/repo" || exit 2
    git checkout -q -b develop 2>/dev/null
    mkdir -p tests
    printf 'check "the total is one" 1\n' > tests/test-total.sh
    git add tests
    git commit -q -m "feat: the base"
    git push -q origin develop
}
branch() {   # branch <name> <file> <content> [<commit message>]: sets SPEC to <name>@<commit>
    git checkout -q -b "$1" develop
    printf '%s\n' "$3" > "$2"
    git add "$2"
    git commit -q -m "${4:-feat: add $2}"
    SPEC="$1@$(git rev-parse HEAD)"
    git checkout -q develop
}
run() {   # run <words...>: the command's output goes to ${WORK}/out, its exit code to CODE
    python3 "${WORK}/tool/work/land_batch.py" --base develop "$@" > "${WORK}/out" 2>&1
    CODE=$?
}
said() { grep -qE -- "$1" "${WORK}/out"; }
in_base() { git --git-dir "${FAKE_ORIGIN}" cat-file -e "develop:$1" 2>/dev/null; }
calls() { if [ -f "${FAKE_STATE}/$1" ]; then grep -c -- "${2:-}" "${FAKE_STATE}/$1"; else echo 0; fi; }
open_pulls() { grep -o '"state": "open"' "${FAKE_STATE}/pulls.json" 2>/dev/null | wc -l | tr -d ' '; }
batch_branches() { git --git-dir "${FAKE_ORIGIN}" for-each-ref --format='%(refname)' 'refs/heads/feature/land-batch-*' | wc -l | tr -d ' '; }

# --- three branches go in with one run of the checks ---
scene three
branch topic/a a 1; A="${SPEC}"
branch topic/b b 1; B="${SPEC}"
branch topic/c c 1; C="${SPEC}"
run "${A}" "${B}" "${C}"
check "three: exit 0" "$([ "${CODE}" = 0 ]; echo $?)"
check "three: all are in the base" "$(in_base a && in_base b && in_base c; echo $?)"
check "three: pr-land was called once, with --merge" "$([ "$(calls land-calls)" = 1 ] && [ "$(calls land-calls --merge)" = 1 ]; echo $?)"
check "three: one merge commit for each branch" \
    "$([ "$(git --git-dir "${FAKE_ORIGIN}" log --format=%s develop | grep -cE '^Merge topic/[abc] \(')" = 3 ]; echo $?)"
short="${B#*@}"
check "three: the pull request lists branch, commit and title" \
    "$(grep -qF "topic/b\` \`${short:0:7}\` feat: add b" "${FAKE_STATE}/pulls.json"; echo $?)"
check "three: one line for each" "$(said '^land-batch: in +topic/a@' && said '^land-batch: in +topic/b@' && said '^land-batch: in +topic/c@'; echo $?)"
check "three: no worktree is left" "$([ "$(git worktree list | wc -l | tr -d ' ')" = 1 ] && [ -z "$(ls "${TMPDIR}")" ]; echo $?)"
run "${A}" "${B}" "${C}"
check "three again: they count as landed, nothing is checked" \
    "$([ "${CODE}" = 0 ] && said 'topic/a@.*already in the base' && [ "$(calls land-calls)" = 1 ]; echo $?)"

# --- only the branch that conflicts stays out ---
scene conflict
branch topic/a shared one; A="${SPEC}"
branch topic/b shared two; B="${SPEC}"
branch topic/c c 1; C="${SPEC}"
run "${A}" "${B}" "${C}"
check "conflict: exit 1" "$([ "${CODE}" = 1 ]; echo $?)"
check "conflict: the one that conflicts is named with the file" "$(said '^land-batch: out +topic/b@.*conflicts with the batch in shared'; echo $?)"
check "conflict: the others are in, checked once" \
    "$(in_base c && [ "$(git --git-dir "${FAKE_ORIGIN}" show develop:shared)" = one ] && [ "$(calls land-calls)" = 1 ]; echo $?)"

# --- only the red branch stays out ---
scene red
branch topic/a a 1; A="${SPEC}"
branch topic/b b 1; B="${SPEC}"
branch topic/x bad 1; X="${SPEC}"
branch topic/d d 1; D="${SPEC}"
run "${A}" "${B}" "${X}" "${D}"
check "red: exit 1" "$([ "${CODE}" = 1 ]; echo $?)"
check "red: the red one is out" "$(said '^land-batch: out +topic/x@.*checks are red' && ! in_base bad; echo $?)"
check "red: the rest is in" "$(in_base a && in_base b && in_base d; echo $?)"
check "red: no pull request or batch branch is left" "$([ "$(open_pulls)" = 0 ] && [ "$(batch_branches)" = 0 ]; echo $?)"

# --- a red branch in each half ---
scene two-red
branch topic/x bad-1 1; X="${SPEC}"
branch topic/a a 1; A="${SPEC}"
branch topic/b b 1; B="${SPEC}"
branch topic/y bad-2 1; Y="${SPEC}"
run "${X}" "${A}" "${B}" "${Y}"
check "two red: both are out, both others in" \
    "$([ "${CODE}" = 1 ] && said 'out +topic/x@' && said 'out +topic/y@' && said 'in +topic/a@' && said 'in +topic/b@' && in_base a && in_base b; echo $?)"

# --- red only together: both are named and the run stops ---
scene pair
branch topic/a pair-a 1; A="${SPEC}"
branch topic/b pair-b 1; B="${SPEC}"
run "${A}" "${B}"
check "pair: exit 1" "$([ "${CODE}" = 1 ]; echo $?)"
check "pair: the two are named together" "$(said 'stopped — each green by itself, red together: topic/a \+ topic/b'; echo $?)"
check "pair: the first is in, the second is out" \
    "$(said 'in +topic/a@' && said 'out +topic/b@.*red together with topic/a' && in_base pair-a && ! in_base pair-b; echo $?)"
check "pair: nothing is left open" "$([ "$(open_pulls)" = 0 ] && [ "$(batch_branches)" = 0 ]; echo $?)"

# --- cut off while waiting: the same command uses the open pull request again ---
scene cut
branch topic/a a 1; A="${SPEC}"
branch topic/b b 1; B="${SPEC}"
echo 1 > "${FAKE_STATE}/cut"
run "${A}" "${B}"
check "cut: a stop that is not a red check halves nothing" \
    "$([ "${CODE}" = 1 ] && said 'stopped — pr-land: stopped — the checks on #1 did not finish' && said 'left +topic/a@' && [ "$(calls land-calls)" = 1 ]; echo $?)"
check "cut: the pull request stays open" "$([ "$(open_pulls)" = 1 ]; echo $?)"
sleep 1   # a commit made a second later would have another sha if it were dated by the clock
run "${A}" "${B}"
check "cut, again: lands through the same pull request" \
    "$([ "${CODE}" = 0 ] && in_base a && in_base b && [ "$(calls gh-calls '^pr create')" = 1 ]; echo $?)"

# --- cut off after a half had landed ---
scene cut-half
branch topic/a a 1; A="${SPEC}"
branch topic/x bad 1; X="${SPEC}"
branch topic/c c 1; C="${SPEC}"
branch topic/d d 1; D="${SPEC}"
echo 4 > "${FAKE_STATE}/cut"
run "${A}" "${X}" "${C}" "${D}"
check "cut after a half: the half is in, the rest is left" \
    "$([ "${CODE}" = 1 ] && in_base c && in_base d && ! in_base a && said 'in +topic/c@' && said 'left +topic/a@'; echo $?)"
run "${A}" "${X}" "${C}" "${D}"
check "cut after a half, again: what landed counts, the rest is settled" \
    "$([ "${CODE}" = 1 ] && said 'topic/c@.*already in the base' && said 'in +topic/a@' && said 'out +topic/x@' && in_base a && ! in_base bad; echo $?)"
check "cut after a half, again: what the first run left open is closed" "$([ "$(open_pulls)" = 0 ] && [ "$(batch_branches)" = 0 ]; echo $?)"

# --- a dry run pushes nothing ---
scene dry
branch topic/a shared one; A="${SPEC}"
branch topic/b shared two; B="${SPEC}"
refs_before="$(git --git-dir "${FAKE_ORIGIN}" for-each-ref)"
run --dry-run "${A}" "${B}"
check "dry run: says what would merge" "$([ "${CODE}" = 1 ] && said 'in +topic/a@.*dry run' && said 'out +topic/b@.*conflicts'; echo $?)"
check "dry run: origin is as it was, gh and pr-land were not called" \
    "$([ "$(git --git-dir "${FAKE_ORIGIN}" for-each-ref)" = "${refs_before}" ] && [ "$(calls gh-calls)" = 0 ] && [ "$(calls land-calls)" = 0 ]; echo $?)"

# --- what is not the read commit stays out ---
scene moved
branch topic/a a 1; A="${SPEC}"
branch topic/b b 1; B="${SPEC}"
git checkout -q topic/b; echo 2 > b2; git add b2; git commit -q -m "feat: after the reading"; git checkout -q develop
branch topic/c c 1; C="${SPEC}"
git push -q origin topic/c
git checkout -q topic/c; echo 2 > c2; git add c2; git commit -q -m "feat: pushed by another"; git push -q origin topic/c
git reset -q --hard "${C#*@}"; git checkout -q develop
printf '# read today\n%s\n\n%s\n' "${A}" "${B}" > "${SCENE}/list"
run --list "${SCENE}/list" "${C}" "topic/none@${A#*@}"
check "moved: a head past the read commit is out" "$(said 'out +topic/b@.*the head of the branch is' && ! in_base b; echo $?)"
check "moved: commits on origin past the read commit are out" "$(said 'out +topic/c@.*past the read commit' && ! in_base c; echo $?)"
check "moved: a branch that does not exist is out" "$(said 'out +topic/none@.*no such branch'; echo $?)"
check "moved: the one read is in, from the list file" "$([ "${CODE}" = 1 ] && in_base a; echo $?)"

# --- a fix that changes an expectation without a reason stays out, as pr-land would keep it out ---
scene fix
branch topic/a tests/test-total.sh 'check "the total is two" 2' "fix: the total"; A="${SPEC}"
branch topic/b b 1; B="${SPEC}"
run "${A}" "${B}"
check "fix: out without the reason" "$(said 'out +topic/a@.*Expectation-change' && in_base b; echo $?)"
branch topic/c tests/test-total.sh 'check "the total is three" 3' "$(printf 'fix: the total\n\nExpectation-change: the total was decided to be three')"; C="${SPEC}"
run "${C}"
check "fix: in with the reason" "$([ "${CODE}" = 0 ] && said 'in +topic/c@'; echo $?)"

# --- a wrong command ---
run "${B}" "${B}"
check "a branch named twice: exit 2" "$([ "${CODE}" = 2 ]; echo $?)"
run
check "no entry: exit 2" "$([ "${CODE}" = 2 ]; echo $?)"

# --- the one line of pr-land that halving rests on ---
check "pr-land still says a red check with these words" \
    "$(grep -qF 'stop "a check failed on #${pr}: ' "${TOOLING}/work/pr-land.sh" && grep -qF 'echo "pr-land: stopped — $1"' "${TOOLING}/work/pr-land.sh"; echo $?)"

echo "test-land-batch: $((cases - fails))/${cases} passed"
[ "${fails}" -eq 0 ]
