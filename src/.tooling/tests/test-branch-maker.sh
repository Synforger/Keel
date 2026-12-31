#!/usr/bin/env bash
# lib/branch_maker.py (作った段の判定) と lib/branch_maker_store.py (記録の読み) の test。 plan_run.py の leftovers を通して確かめる。
# 作り物の HOME (会話の記録)・器の根 (session → タブの段の表)・エージェントの folder (階層 A と B)・repo を置き、
# 作った段が分かる branch と worktree はその段の締めだけに出る事、 持ち主でない段が作った物は作った段に出て持ち主の段では件数だけになる事、
# 記録の無い物は持ち主の段に「作った段は不明」と添えて出る事、 引用・heredoc・道具の結果の中の文字だけの命令は数えない事、
# 同じ名を別の時に作り直した物は後の段になる事、 `for` の繰り返し・改名・worktree の folder の名でも引ける事、 別のエージェントの session と
# folder の無い段は数えない事、 固定費の記録に無い session はタブの控えから段を引く事、 PR は head の branch に付いて行く事、 段でない持ち主の repo はどの段にも出ない事を確かめる。
# 使い方:
#   bash .tooling/tests/test-branch-maker.sh
set -uo pipefail

TOOLING="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
TOOL="${TOOLING}/work/plan_run.py"
PYTHON="$(command -v python3)"
T="$(mktemp -d)"
trap 'rm -rf "${T}"' EXIT
pass=0
fail=0
FAKE_HOME="${T}/home" # 作り物の家。 下の会話の記録の folder はこの変数から組む
export HOME="${FAKE_HOME}"
export AGENT_PLATFORM_ROOT="${T}/platform"
export AGENT_ROOT="${T}/agent"
export DEPLOYED_CLONES_FILE="${T}/no-clones.txt"
unset CLAUDE_CONFIG_DIR
expect() { # <名前> <出力> <期待の正規表現>
    if [[ "$2" =~ $3 ]]; then pass=$((pass + 1)); else fail=$((fail + 1)); echo "FAIL $1: $2"; fi
}
expect_not() { # <名前> <出力> <出てはいけない正規表現>
    if [[ "$2" =~ $3 ]]; then fail=$((fail + 1)); echo "FAIL $1: $2"; else pass=$((pass + 1)); fi
}

RECORDS="${FAKE_HOME}/.claude/projects/-agent"
OTHER_ACCOUNT="${FAKE_HOME}/.claude-work/projects/-agent"
TABLE="${AGENT_PLATFORM_ROOT}/state/token-usage/fixed.jsonl"
mkdir -p "${RECORDS}" "${OTHER_ACCOUNT}" "$(dirname "${TABLE}")" "${AGENT_ROOT}/tiers/A" "${AGENT_ROOT}/tiers/B" "${T}/repos"
for row in "sa tiers/A" "sb tiers/B" "sw tiers/B" "sgone tiers/gone" "sother tiers/B"; do
    read -r session tier <<< "${row}"
    printf '{"session": "%s", "tab": "ses_%s", "tier": "%s"}\n' "${session}" "${session}" "${tier}" >> "${TABLE}"
done

NOW="$(date +%s)"
ran() { # <記録の folder> <session> <打った時刻 (epoch)> <命令> [cwd] [result]: Bash の呼びの行 (result は同じ文を持つ道具の結果の行) を記録に足す
    "${PYTHON}" - "$1/$2.jsonl" "$3" "$4" "${5:-${AGENT_ROOT}}" "${6:-call}" <<'EOF'
import json, sys
from datetime import datetime, timezone

path, at, command, cwd, kind = sys.argv[1:]
stamp = datetime.fromtimestamp(float(at), timezone.utc).isoformat().replace("+00:00", "Z")
block = {"type": "tool_use", "id": "t", "name": "Bash", "input": {"command": command}}
row = {"type": "assistant", "cwd": cwd, "message": {"id": "m", "content": [block]}, "timestamp": stamp}
if kind == "result":
    row = {"type": "user", "cwd": cwd, "message": {"content": [{"type": "tool_result", "content": f"Bash: {command}"}]}, "timestamp": stamp}
with open(path, "a", encoding="utf-8") as handle:
    handle.write(json.dumps(row, separators=(",", ":"), ensure_ascii=False) + "\n")
EOF
}

OWNED="${T}/repos/owned" # 段 A が持つ
OUTSIDE="${T}/repos/outside" # 段でない持ち主
git init -q -b develop "${OWNED}"
git -C "${OWNED}" -c user.name=t -c user.email=t@example.com commit -q --allow-empty -m base
git init -q -b develop "${OUTSIDE}"
git -C "${OUTSIDE}" -c user.name=t -c user.email=t@example.com commit -q --allow-empty -m base
printf '[leftovers]\nroots = ["%s"]\ngh = ["%s"]\nowners = { "%s" = "tiers/A", "%s" = "someone" }\n' \
    "${T}/repos" "${T}/gh" "${OWNED}" "${OUTSIDE}" > "${T}/plan-run.toml"
printf '#!/usr/bin/env bash\ncat "%s" 2>/dev/null\n' "${T}/prs.json" > "${T}/gh"
chmod +x "${T}/gh"
leftovers() { # <段> [--no-pr]
    AGENT_TIER="$1" "${PYTHON}" "${TOOL}" --config "${T}/plan-run.toml" leftovers "${@:2}" 2>&1
}

B=$((NOW - 5000))
export GIT_COMMITTER_DATE="@${B} +0000" # 下で作る branch の reflog の時刻 (= 生まれ)
# 持ち主の段が作った branch と、 持ち主でない段が folder の名の違う worktree と一緒に作った branch
git -C "${OWNED}" branch feature/own
ran "${RECORDS}" sa $((B - 3)) "git -C ${OWNED} branch feature/own develop 2>&1 | tail -1"
git -C "${OWNED}" worktree add -q -b feature/theirs "${T}/trees/theirs-folder" develop
ran "${OTHER_ACCOUNT}" sb $((B - 3)) "cd ${OWNED} && git fetch -q; git worktree add -q -b feature/theirs ${T}/trees/theirs-folder develop"
# 記録の無い branch
git -C "${OWNED}" branch feature/unrecorded
# 引用・heredoc・注釈の中の文字だけ
git -C "${OWNED}" branch feature/quoted
ran "${RECORDS}" sb $((B - 3)) "echo 'git branch feature/quoted' && cat <<'END' > note.md
git switch -c feature/quoted
END
# git checkout -b feature/quoted"
ran "${RECORDS}" sb $((B - 2)) "git branch feature/quoted" "${AGENT_ROOT}" result
# 同じ名を別の時に作り直した: 前に A、 今の物は B
ran "${RECORDS}" sa $((B - 4000)) "git branch feature/again"
git -C "${OWNED}" branch feature/again
ran "${RECORDS}" sb $((B - 3)) "git checkout -q -b feature/again origin/develop"
# for の繰り返しと変数
for name in loop-one loop-two; do git -C "${OWNED}" branch "feature/${name}"; done
ran "${RECORDS}" sb $((B - 3)) "R=${OWNED}; for s in one two; do git -C \$R worktree add -q -b feature/loop-\$s ../trees/loop-\${s} develop; done"
# 改名した branch は、 前の名の命令で引く
git -C "${OWNED}" branch feature/before
git -C "${OWNED}" branch -m feature/before feature/after
ran "${RECORDS}" sb $((B - 3)) "git switch --create feature/before"
# 別のエージェントの session と、 folder の無い段
git -C "${OWNED}" branch feature/foreign
ran "${RECORDS}" sother $((B - 3)) "git branch feature/foreign" "${T}/elsewhere"
git -C "${OWNED}" branch feature/gone-tier
ran "${RECORDS}" sgone $((B - 3)) "git branch feature/gone-tier"
# 作った後に同じ名を打った命令は、 作った命令でない
git -C "${OWNED}" branch feature/later
ran "${RECORDS}" sb $((B + 30)) "git branch feature/later"
# 固定費の記録に行の無い session は、 client のタブの控えでタブを引き、 そのタブの段にする
git -C "${OWNED}" branch feature/rolled
ran "${RECORDS}" srolled $((B - 3)) "git branch feature/rolled"
mkdir -p "${AGENT_PLATFORM_ROOT}/state/claude-pwa-client/data"
printf '{"tab": "ses_sb", "path": "/x/srolled.jsonl"}\nnot json\n' > "${AGENT_PLATFORM_ROOT}/state/claude-pwa-client/data/tab_records.jsonl"
# 段でない持ち主の repo に、 段 B が作った branch
git -C "${OUTSIDE}" branch feature/outside
ran "${RECORDS}" sb $((B - 3)) "git -C ${OUTSIDE} branch feature/outside"

owner="$(leftovers tiers/A --no-pr)"
maker="$(leftovers tiers/B --no-pr)"
expect "the owner lists what it made without a note" "${owner}" 'owned \| branch \| feature/own \| [^|]*最後 [0-9-]+'$'\n'
expect_not "a branch with a known maker carries no note" "${owner}" 'feature/own \| [^'$'\n'']*不明'
expect_not "another tier does not list what the owner made" "${maker}" 'feature/own '
expect "a tier lists the branch it made in a repo of another tier" "${maker}" 'owned \| branch \| feature/theirs '
expect "the worktree goes with its branch" "${maker}" 'owned \| worktree \| theirs-folder '
expect_not "the owner does not list a branch another tier made" "${owner}" 'feature/theirs|theirs-folder'
for name in unrecorded quoted foreign gone-tier later; do
    expect "${name}: the owner lists it as made by an unknown tier" "${owner}" "owned \| branch \| feature/${name} \| [^"$'\n'"]*・作った段は不明"
    expect_not "${name}: another tier does not list it" "${maker}" "feature/${name}"
done
for name in again loop-one loop-two after rolled; do
    expect "${name}: the tier that made it lists it" "${maker}" "owned \| branch \| feature/${name} "
    expect_not "${name}: the owner does not list it" "${owner}" "feature/${name} "
done
expect "the owner's count line names how many of other tiers it left out" "${owner}" 'leftovers: repo 1 本・branch 6・ほかの段の repo 1 本は数えない・ほかの段が作った 7 件は数えない'
expect "the count line of the maker counts the repo it made something in" "${maker}" 'leftovers: repo 1 本・branch 6 / worktree 1・ほかの段の repo 1 本は数えない'
expect_not "a repo whose owner is no tier is listed for nobody" "${owner}${maker}" 'outside \|'

# stash と書きかけは持ち主の段の物で、 作った段の注も付けない
echo x > "${OWNED}/draft.txt"
expect "a dirty tree stays with the owner" "$(leftovers tiers/A --no-pr)" 'owned \| dirty \| 1 \| commit していない file'$'\n'
expect_not "a dirty tree is not the maker's" "$(leftovers tiers/B --no-pr)" 'dirty'
rm "${OWNED}/draft.txt"

# PR は head の branch が手元に在ればその branch と同じ段、 無ければ持ち主の段
pr() { printf '{"number": %s, "title": "t", "headRefName": "%s", "updatedAt": "2027-01-01T00:00:00Z"}' "$1" "$2"; }
printf '[%s, %s, %s]' "$(pr 1 feature/own)" "$(pr 2 feature/theirs)" "$(pr 3 feature/elsewhere)" > "${T}/prs.json"
owner="$(leftovers tiers/A)"
maker="$(leftovers tiers/B)"
expect "the owner lists the PR of its own branch" "${owner}" 'owned \| pr \| #1 '
expect_not "the owner does not list the PR of another tier's branch" "${owner}" '\| pr \| #2 '
expect "a PR whose head is not here is the owner's, as unknown" "${owner}" 'owned \| pr \| #3 \| [^'$'\n'']*・作った段は不明'
expect "the maker lists the PR of its branch" "${maker}" 'owned \| pr \| #2 '
expect_not "the maker lists no other PR" "${maker}" '\| pr \| #(1|3) '

# 意図して残す宣言は、 持ち主でない段の一覧からも除き、 その段では件数にも宣言だけにも数えない
printf '[[leftovers.keep]]\nrepo = "%s"\nkind = "branch"\nname = "feature/theirs"\nreason = "r"\nuntil = "u"\n' "${OWNED}" >> "${T}/plan-run.toml"
maker="$(leftovers tiers/B --no-pr)"
expect_not "a kept branch is not listed for its maker" "${maker}" 'branch \| feature/theirs '
expect_not "the maker does not count the owner's declaration" "${maker}" '意図して残す|宣言だけ'
expect "the owner counts its declaration" "$(leftovers tiers/A --no-pr)" '意図して残す 1 件'

# 判定を直接呼ぶ: 作る形の読み分けと、 reflog の読み。 会話の記録は、 引く branch が無ければ開かない
pure="$(LIB="${TOOLING}/lib" BARE="${T}/bare" "${PYTHON}" - <<'EOF'
import os, subprocess, sys

sys.path.insert(0, os.environ["LIB"])
import branch_maker as m
import branch_maker_store as store


def names(command):
    print(command.split("\n")[0], "=>", sorted(m.created_names(command)))


names("git branch -D feature/x")
names("git branch --show-current")
names("git branch -a > out.txt")
names("git switch feature/x")
names("git switch -qc feature/q")
names("git worktree add ../w/dir feature/x")
names("git -c a=b worktree add --reason why -f -B feature/y ../w/z develop 2>/dev/null")
names("(cd x && git checkout -b feature/p)")
names("grep 'git branch feature/x' notes.md")
print(m.birth_of("0 1 t <t@e> 100 +0900\tcommit: x\n", "b", set()))
print(m.birth_of("", "b", set()))

bare = os.environ["BARE"]
subprocess.run(["git", "init", "-q", "-b", "develop", bare], check=True)


def refuse(home):
    raise AssertionError("records were opened")


store.session_transcript.machine_transcripts = refuse
print("no branch:", store.load_makers([bare], bare))
EOF
)"
expect "deleting, showing and listing branches create nothing" "${pure}" 'git branch -D feature/x => \[\].git branch --show-current => \[\].git branch -a > out.txt => \[\].git switch feature/x => \[\]'
expect "a short flag written together is read" "${pure}" "git switch -qc feature/q => \['feature/q'\]"
expect "worktree add without -b names the folder and the branch" "${pure}" "git worktree add ../w/dir feature/x => \['dir', 'feature/x'\]"
expect "worktree add with -B names the folder and that branch only" "${pure}" "2>/dev/null => \['feature/y', 'z'\]"
expect "a command in parentheses is read" "${pure}" "=> \['feature/p'\]"
expect "a command inside quotes creates nothing" "${pure}" "notes.md => \[\]"
expect "a reflog that does not start with the creation gives no birth" "${pure}" $'None\nNone\n'
expect "with no branch to look up no record is opened" "${pure}" 'no branch: \{'

echo "pass=${pass} fail=${fail}"
[[ "${fail}" -eq 0 ]]
