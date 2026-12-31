#!/bin/bash
# test-parent-hands.sh - 頭のタブの手の数え (lib/parent_hands.py) と週の 1 行 (startup/parent_hands_line.py ← lib/parent_hands_store.py) を、
# 作り物の命令と会話の記録で試す。 turn の途中で手の数を返す行が無い事も、 道具の後の hook (hooks/tool_time_line.py) で見る。
# 外れた所ごとに FAIL を 1 行出す。
#
#   bash .tooling/tests/test-parent-hands.sh
set -uo pipefail

TOOLING="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
HOOK="${TOOLING}/hooks/tool_time_line.py"
LINE="${TOOLING}/startup/parent_hands_line.py"
T="$(mktemp -d)"
trap 'rm -rf "${T}"' EXIT
# 子のタブで流しても頭のタブとして試す (= 子の場合は名指しで AGENT_CHILD=1 を渡す)
unset AGENT_CHILD
fails=0
bad() { fails=$((fails + 1)); printf 'FAIL: %s\n  got: %s\n' "$1" "${2//$'\n'/ | }"; }

# --- 1. 見分けと turn の割りと行の形 (= 判定の部品を直に呼ぶ) ---
judged="$(PYTHONPATH="${TOOLING}/lib" python3 - <<'PY'
from datetime import datetime, timezone
from parent_hands import hand_kind, opens_child, split_turns, week_line

def bash(command):
    return hand_kind("Bash", {"command": command})

cases = [
    ("Read は読む", hand_kind("Read", {"file_path": "/x"}), "read"),
    ("Grep は探す", hand_kind("Grep", {"pattern": "x"}), "search"),
    ("Glob は探す", hand_kind("Glob", {"pattern": "*"}), "search"),
    ("Edit は数えない", hand_kind("Edit", {"file_path": "/x"}), None),
    ("cat は読む", bash("cat a.txt"), "read"),
    ("cd の後の sed -n は読む", bash("cd /x && sed -n 1,5p a.txt"), "read"),
    ("sed -i は数えない", bash("sed -i 's/a/b/' a.txt"), None),
    ("grep は探す", bash("grep -rn foo src | head"), "search"),
    ("git -C の log は読む", bash("git -C /repo log --oneline -3"), "read"),
    ("git grep は探す", bash("git grep foo"), "search"),
    ("git commit は数えない", bash("git commit -m x -- a"), None),
    ("python3 の script は数えない", bash("python3 tool.py"), None),
    ("pytest は試験", bash("cd /x && uv run pytest -q | tail -3"), "test"),
    ("python3 -m pytest は試験", bash("python3 -m pytest tests"), "test"),
    ("bash tests/… は試験", bash("bash .tooling/tests/test-a.sh"), "test"),
    ("make は build", bash("make all"), "test"),
    ("試験は後ろの段でも試験", bash("ls && npm test"), "test"),
    ("heredoc の中の語は数えない", bash("tabs send x - <<'EOF'\ncat a\nEOF"), None),
    ("環境の代入の後の命令で見分ける", bash("FOO=1 rg foo"), "search"),
    ("tabs new は子を立てる", opens_child("Bash", {"command": "cd /x && tabs new 'work' task.md"}), True),
    ("本文の中の tabs new は数えない", opens_child("Bash", {"command": "echo 'tabs new x'"}), False),
    ("tabs send は子を立てない", opens_child("Bash", {"command": "tabs send ses_x a.md"}), False),
]

def user(prompt, text=None, result=False):
    content = [{"type": "tool_result", "tool_use_id": "t", "content": "x"}] if result else (text or "hi")
    return {"type": "user", "promptId": prompt, "message": {"content": content}}

def assistant(*calls, ts="2026-12-07T01:00:00Z"):
    return {"type": "assistant", "timestamp": ts,
            "message": {"content": [{"type": "tool_use", "name": name, "input": tool_input} for name, tool_input in calls]}}

read = ("Read", {"file_path": "/x"})
rows = [
    user("p1", "起動"), assistant(read, read), user("p1", result=True),
    user("p2", "頼み"), assistant(*[read] * 12), assistant(("Bash", {"command": "tabs new w t.md"})),
    user("p2", result=True),
    user("p3", "old"), assistant(read, ts="2026-11-01T00:00:00Z"),
    user("p4", '<session-rollover phase="start">\nx'), assistant(*[read] * 13),
    {"type": "assistant", "isSidechain": True, "timestamp": "2026-12-07T01:00:00Z",
     "message": {"content": [{"type": "tool_use", "name": "Read", "input": {}}]}},
]
turns = split_turns(rows, datetime(2026, 12, 1, tzinfo=timezone.utc))
cases += [
    ("turn は promptId で 4 つ", len(turns), 4),
    ("最初の turn は起動", turns[0].is_startup, True),
    ("2 つ目は起動でない", turns[1].is_startup, False),
    ("入れ替えの起動の turn も起動", turns[3].is_startup, True),
    ("2 つ目の turn の手は 12", turns[1].hands, 12),
    ("2 つ目の turn の呼びは 13", turns[1].calls, 13),
    ("子を 1 つ立てた", turns[1].child_units, 1),
    ("窓の外の呼びは数えない", turns[2].calls, 0),
]
legacy = [
    {"type": "user", "message": {"content": "a"}}, assistant(read),
    {"type": "user", "message": {"content": [{"type": "tool_result", "tool_use_id": "t"}]}}, assistant(read),
    {"type": "user", "isMeta": True, "message": {"content": "meta"}},
    {"type": "user", "message": {"content": [{"type": "text", "text": "b"}]}}, assistant(read),
]
legacy_turns = split_turns(legacy, datetime(2026, 12, 1, tzinfo=timezone.utc))
cases += [("promptId の無い記録は道具の結果と meta で割らない", [turn.calls for turn in legacy_turns], [2, 1])]
cases += [(
    "週の行の形",
    week_line("tiers/P", turns),
    "parent_hands: tiers/P 7d head read/search/test 27 of 28 calls (96%; read 27 search 0 test 0)"
    " / child units 1 / turns at 12+ 1 (12 calls)",
)]
cases += [("呼びの無い週は割合を none", week_line("normal", []),
           "parent_hands: normal 7d head read/search/test 0 of 0 calls (none; read 0 search 0 test 0)"
           " / child units 0 / turns at 12+ 0 (0 calls)")]
for name, got, want in cases:
    if got != want:
        print(f"{name}: want={want!r} got={got!r}")
PY
)"
[ -z "${judged}" ] || while IFS= read -r line; do bad "判定: ${line%%:*}" "${line#*: }"; done <<< "${judged}"

# --- 2. hook: 同じ turn で 12 回を越えて読んでも、 手の数の行は返さない ----------------------------------------------------
got="$(for ((i = 0; i < 14; i++)); do
    printf '{"hook_event_name":"PostToolUse","session_id":"s1","prompt_id":"p2","tool_name":"Read","tool_input":{"file_path":"/x"},"duration_ms":1500}' \
        | TURN_HANDS_STATE_DIR="${T}/state" python3 "${HOOK}"
done | grep -c 'hands')"
[ "${got}" = 0 ] || bad 'hook: 手の数の行を返さない' "${got} 行"
[ ! -e "${T}/state" ] || bad 'hook: 手の数を書き残さない' "$(ls "${T}/state")"

# --- 3. 週の行: 作り物の固定費の記録と会話の記録で、 入口の 1 行を見る ---
HOME_DIR="${T}/home"
PLATFORM="${T}/platform"
mkdir -p "${HOME_DIR}/.claude/projects/-x" "${PLATFORM}/state/token-usage" "${T}/agentx"
now="$(python3 -c 'from datetime import datetime, timezone; print(datetime.now(timezone.utc).isoformat())')"
{
    printf '{"phase":"startup","session":"h1","agent_dir":"agentx","tier":"tiers/P","child":false}\n'
    printf '{"phase":"startup","session":"c1","agent_dir":"agentx","tier":"tiers/P","child":true}\n'
    printf '{"phase":"startup","session":"o1","agent_dir":"other","tier":"tiers/P","child":false}\n'
    printf 'not json\n'
} > "${PLATFORM}/state/token-usage/fixed.jsonl"
for session in h1 c1 o1; do
    {
        printf '{"type":"user","promptId":"a","message":{"content":"start"}}\n'
        printf '{"type":"assistant","timestamp":"%s","message":{"content":[{"type":"tool_use","name":"Read","input":{}}]}}\n' "${now}"
        printf '{"type":"user","promptId":"b","message":{"content":"work"}}\n'
        printf '{"type":"assistant","timestamp":"%s","message":{"content":[{"type":"tool_use","name":"Grep","input":{}},{"type":"tool_use","name":"Bash","input":{"command":"tabs new w t.md"}},{"type":"tool_use","name":"Edit","input":{}}]}}\n' "${now}"
    } > "${HOME_DIR}/.claude/projects/-x/${session}.jsonl"
done
want='parent_hands: tiers/P 7d head read/search/test 2 of 4 calls (50%; read 1 search 1 test 0) / child units 1 / turns at 12+ 0 (0 calls)'
got="$(HOME="${HOME_DIR}" AGENT_PLATFORM_ROOT="${PLATFORM}" AGENT_TIER=tiers/P python3 "${LINE}" --root "${T}/agentx")"
[ "${got}" = "${want}" ] || bad '週の行: 頭の会話だけを数える (= 子と別のエージェントは数えない)' "${got}"
got="$(HOME="${HOME_DIR}" AGENT_PLATFORM_ROOT="${PLATFORM}" AGENT_TIER= python3 "${LINE}" --root "${T}/agentx")"
[ "${got}" = 'parent_hands: normal 7d head read/search/test 0 of 0 calls (none; read 0 search 0 test 0) / child units 0 / turns at 12+ 0 (0 calls)' ] \
    || bad '週の行: 会話の無い階層も 1 行 (= 既定は normal)' "${got}"
got="$(HOME="${HOME_DIR}" AGENT_PLATFORM_ROOT="${T}/none" python3 "${LINE}" --root "${T}/agentx" --all-tiers; echo "exit=$?")"
[ "${got}" = 'exit=0' ] || bad '週の行: 固定費の記録が無ければ何も出さずに 0 で終わる' "${got}"

[ "${fails}" -eq 0 ] && echo "test-parent-hands: all passed"
exit "${fails}"
