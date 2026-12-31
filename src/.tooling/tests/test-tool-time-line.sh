#!/bin/bash
# test-tool-time-line.sh - tool_time_line.py が、 1 秒以上かかった道具の呼び出しにだけ、 道具の名前と秒の 1 行を文脈に返し、 30 秒を超えた呼びと
# 裏へ回された命令には直すか渡すかの 1 行を足し (試験と build を除く)、 設定の行が 1 秒未満の呼びでは python を起こさない事を試す。
# 作り物の PostToolUse の入力を渡し、 出た行と黙った所を見る。 外れた所ごとに FAIL を 1 行出す。
set -u
HOOK="$(cd "$(dirname "$0")/.." && pwd)/hooks/tool_time_line.py"
fails=0

# run <payload json>
run() {
    printf '%s' "$1" | python3 "${HOOK}"
}

# context <output>: additionalContext の文字 (= 出力が無ければ空)
context() {
    printf '%s' "$1" | python3 -c 'import json,sys
text = sys.stdin.read()
print(json.loads(text)["hookSpecificOutput"]["additionalContext"] if text.strip() else "", end="")'
}

# expect <case> <want> <payload>
expect() {
    local out got
    out="$(run "$3")"
    got="$(context "${out}")"
    [ "${got}" = "$2" ] || { echo "FAIL $1: want='$2' got='${got}'"; fails=$((fails + 1)); }
}

expect "12.3 秒の Bash は行を出す" "[time] Bash 12.3s" '{"hook_event_name":"PostToolUse","tool_name":"Bash","duration_ms":12300}'
expect "ちょうど 1 秒は出す" "[time] Bash 1.0s" '{"tool_name":"Bash","duration_ms":1000}'
expect "999 ms は黙る" "" '{"tool_name":"Bash","duration_ms":999}'
expect "Read の 12 ms は黙る" "" '{"tool_name":"Read","duration_ms":12}'
NOTE="30 秒を超えた。原因を当てて縮めるか、持ち主の Deck の行に渡す"
expect "100 秒からは整数の秒" "[time] Bash 145s"$'\n'"${NOTE}" '{"tool_name":"Bash","duration_ms":145400}'
expect "99.9 秒は小数 1 桁" "[time] Bash 99.9s"$'\n'"${NOTE}" '{"tool_name":"Bash","duration_ms":99900}'
expect "道具は何でも出す" "[time] WebFetch 2.5s" '{"tool_name":"WebFetch","duration_ms":2500}'
expect "MCP の道具も出す" "[time] mcp__claude-in-chrome__computer 3.0s" '{"tool_name":"mcp__claude-in-chrome__computer","duration_ms":3000}'
expect "所要の無い payload は黙る" "" '{"tool_name":"Bash"}'
expect "数でない所要は黙る" "" '{"tool_name":"Bash","duration_ms":"12000"}'
expect "真偽の所要は黙る" "" '{"tool_name":"Bash","duration_ms":true}'
expect "負の所要は黙る" "" '{"tool_name":"Bash","duration_ms":-5}'
expect "読めない入力は黙る" "" 'not json'
expect "空の入力は黙る" "" ''

expect "ちょうど 30 秒は足す" "[time] Bash 30.0s"$'\n'"${NOTE}" '{"tool_name":"Bash","duration_ms":30000,"tool_input":{"command":"curl -s x"}}'
expect "30 秒に満たない命令には足さない" "[time] Bash 29.9s" '{"tool_name":"Bash","duration_ms":29900,"tool_input":{"command":"curl -s x"}}'
expect "道具は何でも足す" "[time] WebFetch 31.0s"$'\n'"${NOTE}" '{"tool_name":"WebFetch","duration_ms":31000,"tool_input":{"url":"x"}}'
expect "打ち切りで裏へ回された命令は、 30 秒未満でも足す" "[time] Bash 5.0s"$'\n'"${NOTE}" \
    '{"tool_name":"Bash","duration_ms":5000,"tool_input":{"command":"watch-thing"},"tool_response":{"stdout":"","backgroundTaskId":"b1","timedOutAfterMs":5000}}'
expect "結果の文だけで裏へ回されたと読める時も足す" "[time] Bash 5.0s"$'\n'"${NOTE}" \
    '{"tool_name":"Bash","duration_ms":5000,"tool_input":{"command":"watch-thing"},"tool_response":"Command did not complete within its 5s timeout and was moved to the background (ID: b2)."}'
expect "出力の中身の同じ文では足さない" "[time] Bash 5.0s" \
    '{"tool_name":"Bash","duration_ms":5000,"tool_input":{"command":"cat a"},"tool_response":{"stdout":"Command did not complete within its","stderr":""}}'
expect "自分で裏へ出した命令には足さない" "[time] Bash 5.0s" \
    '{"tool_name":"Bash","duration_ms":5000,"tool_input":{"command":"sleep 60","run_in_background":true},"tool_response":{"stdout":"","backgroundTaskId":"b3"}}'
for command in "pytest -q" "make all" "npm run build" "heavy-run --label x -- pytest" "cd /x && cargo test"; do
    expect "試験と build には足さない: ${command}" "[time] Bash 45.0s" \
        "{\"tool_name\":\"Bash\",\"duration_ms\":45000,\"tool_input\":{\"command\":\"${command}\"}}"
done

# 型の設定の行は、 所要が 1000 ms 未満なら python を起こさず、 それ以上は入口へ渡して同じ行を返す
LINES="$(python3 - "$(dirname "${HOOK}")/../../templates/claude-parent.json" <<'PY'
import json, sys
hooks = json.load(open(sys.argv[1], encoding="utf-8"))["settings"]["hooks"]
for event in ("PostToolUse", "PostToolUseFailure"):
    print(next(hook["command"] for entry in hooks[event] for hook in entry["hooks"] if "tool_time_line" in hook["command"]))
PY
)"
WORK="$(mktemp -d)"
trap 'rm -rf "${WORK}"' EXIT
REAL_PYTHON="$(command -v python3)"
mkdir -p "${WORK}/bin"
printf '#!/bin/sh\necho "$@" >> "%s/started"\nexec "%s" "$@"\n' "${WORK}" "${REAL_PYTHON}" > "${WORK}/bin/python3"
chmod +x "${WORK}/bin/python3"
# wired <case> <want の行> <payload>: 2 本の設定の行に payload を渡し、 出た行と、 python を起こしたか (= 行が在る時だけ) を見る
wired() {
    local line out got
    while IFS= read -r line; do
        rm -f "${WORK}/started"
        out="$(printf '%s' "$3" | PATH="${WORK}/bin:${PATH}" AGENT_ROOT="$(dirname "${HOOK}")/../.." /bin/sh -c "${line}")"
        rm -f "${WORK}/seen"; [ -e "${WORK}/started" ] && : > "${WORK}/seen"
        got="$(context "${out}")"
        [ "${got}" = "$2" ] || { echo "FAIL 配線 $1: want='$2' got='${got}'"; fails=$((fails + 1)); }
        if [ -z "$2" ]; then
            [ ! -e "${WORK}/seen" ] || { echo "FAIL 配線 $1: python を起こした"; fails=$((fails + 1)); }
        else
            [ -e "${WORK}/seen" ] || { echo "FAIL 配線 $1: python を起こしていない"; fails=$((fails + 1)); }
        fi
    done <<< "${LINES}"
}
wired "軽い命令" "" '{"tool_name":"Bash","tool_input":{"command":"ls"},"duration_ms":28}'
wired "999 ms" "" '{"tool_name":"Bash","duration_ms":999}'
wired "所要の無い payload" "" '{"tool_name":"Bash"}'
wired "出力の中の duration_ms の文字は数えない" "" '{"tool_name":"Bash","tool_response":{"stdout":"\"duration_ms\":5000"},"duration_ms":12}'
wired "ちょうど 1 秒" "[time] Bash 1.0s" '{"tool_name":"Bash","duration_ms":1000}'
wired "空白の在る JSON" "[time] Bash 2.5s" '{"tool_name": "Bash", "duration_ms": 2500}'
wired "30 秒超え" "[time] Bash 31.0s"$'\n'"${NOTE}" '{"tool_name":"Bash","tool_input":{"command":"curl x"},"duration_ms":31000}'

[ "${fails}" -eq 0 ] && echo "test-tool-time-line: all passed"
exit "${fails}"
