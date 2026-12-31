#!/bin/bash
# test-staged-docs.sh - commit の検査 (.githooks/pre-commit の段 3 = commit/check_staged_docs.py) は stage した file と
# その段だけを見る。 それでも、 stage した file の赤は、 全部を見る検査 (docs-scan・check-*.py の 6 本・
# check-static-capacity.sh の全体の流し) が同じ file に出す行と一致する: 赤の見本を 1 つずつ stage して並べる。
# stage していない file の赤は出さず、 入口の番人が拒む段の file は今までどおり見ず、 番人への may-read は
# 1 回の commit で 1 回以下。 常時読み込みの容量を超えて止まる時だけは別で、 削る候補の一覧 (capacity-candidates.py) が
# 発火の実績を全部の段から引くので、 番人へもう一度訊く (その回数はここでは数えない)。 番人は作り物 (AREA_GUARD_HOOK) で、 `shut` という名の段を拒み、 問いを 1 行ずつ書き残す。
#
#   bash .tooling/tests/test-staged-docs.sh
set -uo pipefail

SRC="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
T="$(cd "$(mktemp -d)" && pwd -P)"
trap 'rm -rf "${T}"' EXIT
pass=0
fail=0

check() { # <what> <command...>
    local what="$1"
    shift
    if "$@"; then pass=$((pass + 1)); else fail=$((fail + 1)); echo "FAIL: ${what}"; cat "${T}/out" 2>/dev/null; fi
}
has() { grep -qF -- "$1" "${T}/out"; }
lacks() { ! grep -qF -- "$1" "${T}/out"; }

export GIT_CONFIG_GLOBAL="${T}/gitconfig" GIT_CONFIG_NOSYSTEM=1
: > "${GIT_CONFIG_GLOBAL}"
export AGENT_PLATFORM_ROOT="${T}/platform"

R="${T}/agent"
mkdir -p "${R}/.githooks"
cp "${SRC}/../.githooks/pre-commit" "${R}/.githooks/pre-commit"
cp -R "${SRC}" "${R}/.tooling"
rm -rf "${R}/.tooling/tests" "${R}/.tooling/docs-check/local-excludes.txt"
printf '#!/usr/bin/env bash\nexit 0\n' > "${R}/.tooling/commit/precommit-conflict-check.sh"
git -C "${R}" init -q -b work

cat > "${T}/guard.py" <<'PY'
import os
import sys

folders = sys.argv[2:]
with open(os.environ["GUARD_LOG"], "a", encoding="utf-8") as log:
    log.write(" ".join(folders) + "\n")
refused = [folder for folder in folders if os.path.basename(folder) == "shut"]
print("\n".join(refused), file=sys.stderr)
sys.exit(1 if refused else 0)
PY
export AREA_GUARD_HOOK="${T}/guard.py" GUARD_LOG="${T}/guard.log"

doc() { # <path> <body lines...>
    local path="${R}/$1"
    shift
    mkdir -p "$(dirname "${path}")"
    { printf -- '---\ntitle: sample\ndescription: sample\n---\n\n'; printf '%s\n' "$@"; } > "${path}"
}
fill() { head -c "$1" /dev/zero | tr '\0' x; }

doc CLAUDE.md "root"
doc rules/always.md "root rules"
doc profile/profile.md "who"
doc tiers/_template-tier/_README.md "{{担当の名前}} の段"

# hook <path>...: stage only these and run the commit hook as git does; the questions to the guard start from none
hook() {
    git -C "${R}" rm -r -f -q --cached --ignore-unmatch . >/dev/null
    git -C "${R}" add -- "$@"
    : > "${GUARD_LOG}"
    (cd "${R}" && bash .githooks/pre-commit) > "${T}/out" 2>&1
}
asked() { wc -l < "${GUARD_LOG}" | tr -d ' '; }

# the red lines of the hook's output, without its summary lines
hook_reds() {
    grep -E '^docs-check: [^ ]+: |^  \./|^  CLAUDE\.md: |^  - .* B > [0-9]+ B' "${T}/out" | LC_ALL=C sort -u
}

# the red lines the checks give for <path> when they look at everything, in the hook's words
full_reds() {
    (cd "${R}" && python3 - "$1" <<'PY'
import subprocess
import sys

target = sys.argv[1]
folder = target.rsplit("/", 1)[0] + "/" if "/" in target else ""


def lines(*command):
    return subprocess.run(command, capture_output=True, text=True, check=False).stdout.splitlines()


found = set()
for row in lines(sys.executable, ".tooling/docs-check/docs-scan.py"):
    step, level, message = row.split("\t", 2)
    path, _, reason = message.partition(": ")
    if level != "fail" or path.removeprefix("./") != target:
        continue
    found.add(f"  {path}: {reason}" if step == "2" else f"docs-check: {target}: {reason}")
for script, arguments in (("check-positive-form.py", []), ("check-equals-asides.py", []), ("check-vision-shape.py", ["."]),
                          ("check-rule-references.py", []), ("check-unit-body.py", ["."]), ("check-bare-files.py", ["."])):
    for row in lines(sys.executable, f".tooling/docs-check/{script}", *arguments):
        path, _, reason = row.partition("\t")
        named = path.split(":")[0]
        if named == target or (named.endswith("/") and named == folder):
            found.add(f"docs-check: {path}: {reason}")
found.update(row for row in lines("bash", ".tooling/startup/check-static-capacity.sh", "--commit")
             if row.startswith("  - ") and " B > " in row)
print("\n".join(sorted(found)))
PY
    )
}

# same <what> <text a red line holds> <path>: stage the path alone; the hook stops, shows the red, and its red lines are
# the ones the full checks give for it. The sample is taken away afterwards, so one red is in the tree at a time.
same() {
    local what="$1" text="$2" path="$3" status questions
    hook "${path}"
    status=$?
    questions="$(asked)"  # before the full checks below ask the guard themselves
    check "${what}: the commit stops" [ "${status}" -eq 1 ]
    check "${what}: the red is shown" has "${text}"
    check "${what}: the same red lines as the checks that look at everything" [ "$(hook_reds)" = "$(full_reds "${path}")" ]
    case ${what} in
        "static capacity"*) ;;  # the list of what to cut walks every tier for the rule hits
        *) check "${what}: the guard is asked once at most" [ "${questions}" -le 1 ] ;;
    esac
    rm -f "${R}/${path}"
}

doc tiers/a/rules/always.md "### 落ちた段だけ直して投げ直さない"
same "check-positive-form" "主文が否定形" tiers/a/rules/always.md
doc tiers/a/.claude/skills/x/SKILL.md "手順 (= 言い足し)"
same "check-equals-asides" "言い足し" tiers/a/.claude/skills/x/SKILL.md
doc tiers/a/vision.md "## 今どこ" "" "here"
same "check-vision-shape" "missing required section" tiers/a/vision.md
doc tiers/a/_README.md 'read `rules/nothing.md`'
same "check-rule-references" "rules/nothing.md" tiers/a/_README.md
doc tiers/a/plans/p.md "| 単位 | 中身 |" "|---|---|" "| U1 | first |"
same "check-unit-body" "docs-check: tiers/a/plans/p.md:6" tiers/a/plans/p.md
for i in 1 2 3 4 5 6 7 8 9; do doc "tiers/a/research/r${i}.md" "r"; done
same "check-bare-files" "docs-check: tiers/a/research/" tiers/a/research/r1.md
rm -rf "${R}/tiers/a/research"

mkdir -p "${R}/tiers/a"
echo "no frontmatter here" > "${R}/tiers/a/headless.md"
same "step 1" "no frontmatter" tiers/a/headless.md
doc tiers/a/left.md "{{担当の名前}}"
same "step 5" "leftover placeholder" tiers/a/left.md
printf -- '---\ntitle: big\ndescription: big\ncapacity: 1KB\n---\n%s\n' "$(fill 2000)" > "${R}/tiers/a/big.md"
same "step 2" "  ./tiers/a/big.md: " tiers/a/big.md
doc CLAUDE.md "$(fill 18000)"
same "step 2 of CLAUDE.md" "CLAUDE.md: " CLAUDE.md
doc CLAUDE.md "root"

doc tiers/a/rules/always.md "$(fill 21000)"
same "static capacity of a tier" "  - tiers/a: " tiers/a/rules/always.md
doc tiers/a/tiers/low/_README.md "$(fill 11000)"
same "static capacity of a tier below" "  - tiers/a/tiers/low: " tiers/a/tiers/low/_README.md
doc profile/profile.md "$(fill 50000)"
same "static capacity of the parent" "  - agent parent: " profile/profile.md
doc profile/profile.md "who"
mkdir -p "${R}/tiers/a/.claude/skills/wide"
printf -- '---\nname: wide\ndescription: %s\n---\n\nbody\n' "$(fill 5000)" > "${R}/tiers/a/.claude/skills/wide/SKILL.md"
hook tiers/a/.claude/skills/wide/SKILL.md
check "a skill listing over its tier's limit stops the commit" [ $? -eq 1 ]
check "it names the listing" has "  - tiers/a skills listing: "
rm -rf "${R}/tiers/a/.claude/skills/wide"

# --- only what is staged, and its tiers -------------------------------------------------------------------------------
doc tiers/b/rules/always.md "### 落ちた段だけ直して投げ直さない" "$(fill 21000)"
doc good.md "fine"
hook good.md
check "reds of files the commit does not name do not stop it" [ $? -eq 0 ]
check "and are not shown" lacks "tiers/b"
check "a commit outside every tier asks the guard nothing" [ "$(asked)" -eq 0 ]

doc tiers/a/rules/always.md "fine"
doc tiers/a/tiers/low/_README.md "fine"
hook tiers/a/rules/always.md tiers/a/tiers/low/_README.md good.md
check "several tiers in one commit pass" [ $? -eq 0 ]
check "and ask the guard once" [ "$(asked)" -eq 1 ]
check "about the tiers of the staged files only" [ "$(cat "${GUARD_LOG}")" = "${R}/tiers/a ${R}/tiers/a/tiers/low" ]

printf 'no frontmatter here\n%s\n' "$(fill 21000)" > "${R}/shut.md"
mkdir -p "${R}/tiers/shut/rules"
mv "${R}/shut.md" "${R}/tiers/shut/rules/always.md"
hook tiers/shut/rules/always.md
check "a file of a refused tier is not looked at, as by the checks that look at everything" [ $? -eq 0 ]
check "neither its path nor its size is shown" lacks "tiers/shut"
check "after one question" [ "$(asked)" -eq 1 ]

# --- a check that breaks is not read as green -------------------------------------------------------------------------
doc tiers/a/vision.md "## 今どこ" "" "here" "" "## 到達点" "" "there"
cp "${R}/.tooling/docs-check/check-vision-shape.py" "${T}/vision.py"
printf 'def findings(root, only=None):\n    raise ValueError("the check broke")\n' > "${R}/.tooling/docs-check/check-vision-shape.py"
hook tiers/a/vision.md
check "a check that breaks stops the commit" [ $? -eq 1 ]
check "and is named" has "docs-check: check-vision-shape.py: did not finish (ValueError: the check broke)"
cp "${T}/vision.py" "${R}/.tooling/docs-check/check-vision-shape.py"

printf '\xff\xfe broken\n' >> "${R}/tiers/a/vision.md"
hook tiers/a/vision.md
check "a file a check cannot read stops the commit" [ $? -eq 1 ]
check "and the check that could not read it is named" has "check-vision-shape.py: did not finish (UnicodeDecodeError"

echo "test-staged-docs: ${pass} passed, ${fail} failed"
[ "${fail}" -eq 0 ]
