#!/bin/bash
# test-answer-only-gate.sh - 操作者が手を止めろと言った後に、 書く手だけが止まり、 読む手は通り、 次の発話で解ける事と、 問いや分からないだけの発話では
# 止まらない事と、 設定の行が印の無い時に python を起こさない事を試す。
# 作り物の UserPromptSubmit と Stop と PreToolUse の入力を hook に渡し、 止めた所と黙った所を見る。 外れた所ごとに FAIL を 1 行出す。
set -u
HOOKS="$(cd "$(dirname "$0")/.." && pwd)/hooks"
WORK="$(mktemp -d)"
trap 'rm -rf "${WORK}"' EXIT
export ANSWER_ONLY_STATE_DIR="${WORK}/state"
unset PWA_SID  # 印の鍵になるタブの id は、 試験が自分で置く
fails=0

# say <session> <prompt>: 発話の hook に 1 発話を渡す
say() {
    python3 - "$1" "$2" <<'PY' | python3 "${HOOKS}/answer_only_mark.py"
import json, sys
print(json.dumps({"hook_event_name": "UserPromptSubmit", "session_id": sys.argv[1], "prompt": sys.argv[2]}))
PY
}

# stop <session> [prompt_id]: turn の終わりを hook に渡す
stop() {
    printf '{"hook_event_name":"Stop","session_id":"%s","prompt_id":"%s","stop_hook_active":false}' "$1" "${2:-}" \
        | python3 "${HOOKS}/answer_only_mark.py"
}

# call <session> <tool> <tool_input json> [prompt_id]: 道具の hook に 1 回の呼び出しを渡し、 出力を返す
call() {
    printf '{"hook_event_name":"PreToolUse","session_id":"%s","prompt_id":"%s","tool_name":"%s","tool_input":%s}' "$1" "${4:-}" "$2" "$3" \
        | python3 "${HOOKS}/answer_only_gate.py"
}

# shell <deny|pass> <case> <command>: 印のある session s1 に Bash の命令 1 本を渡す
shell() {
    expect "$2" "$1" "$(call s1 Bash "$(python3 -c 'import json,sys; print(json.dumps({"command": sys.argv[1]}))' "$3")")"
}

# tool <deny|pass> <tool> [tool_input json]: 印のある session s1 に道具の呼び出し 1 回を渡す
tool() {
    local input="${3:-}"
    [ -n "${input}" ] || input='{}'
    expect "$2 ${input}" "$1" "$(call s1 "$2" "${input}")"
}

# expect <case> <deny|pass> <output>
expect() {
    local said="pass"
    printf '%s' "$3" | grep -q '"permissionDecision": "deny"' && said="deny"
    [ "${said}" = "$2" ] || { echo "FAIL $1: want=$2 got=${said} out=$3"; fails=$((fails + 1)); }
}

# judged <deny|pass> <prompt>: 1 発話を渡し、 続く Edit が止まるかを見る
judged() {
    say judged "$2"
    expect "発話「$2」" "$1" "$(call judged Edit '{"file_path":"/x/a.md"}')"
}

# asked <yes|no> <prompt>: 答えだけを求める発話と読むか (= `ready_units_gate.py` が黙る条件)。 読む発話でも、 手は止まらない
asked() {
    local got
    got="$(PYTHONPATH="${HOOKS}/../lib" python3 -c 'import sys; from answer_only import answer_only_words
print("yes" if answer_only_words(sys.argv[1]) else "no")' "$2")"
    [ "${got}" = "$1" ] || { echo "FAIL 答えだけの読み「$2」: want=$1 got=${got}"; fails=$((fails + 1)); }
    judged pass "$2"
}

say s1 "まず答えて。普通に何もせず"

# 書く手は止まる
expect "Edit は止まる" deny "$(call s1 Edit '{"file_path":"/x/a.md","old_string":"a","new_string":"b"}')"
expect "Write は止まる" deny "$(call s1 Write '{"file_path":"/x/a.md","content":"a"}')"
expect "git commit は止まる" deny "$(call s1 Bash '{"command":"git commit -m x"}')"
expect "git -C の commit は止まる" deny "$(call s1 Bash '{"command":"git -C /repo commit -m x"}')"
expect "git worktree add は止まる" deny "$(call s1 Bash '{"command":"git worktree add ../w -b feature/x"}')"
expect "別のタブに訊く tabs send は通る (答えを集める手)" pass "$(call s1 Bash '{"command":"tabs send ses_1 /tmp/a.md"}')"
expect "本文を標準入力で渡す tabs send は通る (heredoc の中の > も書く手でない)" pass "$(call s1 Bash '{"command":"tabs send ses_1 /dev/stdin <<'"'"'EOF'"'"'\n本文 > で書く\nEOF"}')"
expect "本文の file を書いてから送る形は止まる" deny "$(call s1 Bash '{"command":"cat > /tmp/b.md <<'"'"'EOF'"'"'\nx\nEOF\ntabs send ses_1 /tmp/b.md"}')"
expect "tabs new は止まる" deny "$(call s1 Bash '{"command":"tabs new 題 /tmp/a.md"}')"
expect "Deck の書き込みは止まる" deny "$(call s1 Bash '{"command":"tabs deck set 1 --description x"}')"
expect "file へのリダイレクトは止まる" deny "$(call s1 Bash '{"command":"echo hi > out.txt"}')"
expect "追記は止まる" deny "$(call s1 Bash '{"command":"echo hi >> out.txt"}')"
expect "rm は止まる" deny "$(call s1 Bash '{"command":"cd /x && rm -f a.txt"}')"
expect "sed -i は止まる" deny "$(call s1 Bash '{"command":"sed -i s/a/b/ f.txt"}')"
expect "env の包みの中の mv は止まる" deny "$(call s1 Bash '{"command":"FOO=1 env mv a b"}')"
expect "gh pr create は止まる" deny "$(call s1 Bash '{"command":"gh pr create --title x"}')"
expect "パイプの後ろの tee は止まる" deny "$(call s1 Bash '{"command":"ls | tee list.txt"}')"

# 読む手は通る
expect "Read は通る" pass "$(call s1 Read '{"file_path":"/x/a.md"}')"
expect "Grep は通る" pass "$(call s1 Grep '{"pattern":"a"}')"
expect "Glob は通る" pass "$(call s1 Glob '{"pattern":"*.md"}')"
expect "ls は通る" pass "$(call s1 Bash '{"command":"ls -la /x"}')"
expect "grep のパイプは通る" pass "$(call s1 Bash '{"command":"cat a.txt | grep b | wc -l"}')"
expect "git log と status と diff は通る" pass "$(call s1 Bash '{"command":"git -C /repo log -1 && git status --short && git diff"}')"
expect "git fetch は通る" pass "$(call s1 Bash '{"command":"git fetch origin"}')"
expect "tabs の一覧は通る" pass "$(call s1 Bash '{"command":"tabs deck mine && tabs children && tabs deck show 1"}')"
expect "/dev/null と 2>&1 は書く手でない" pass "$(call s1 Bash '{"command":"grep x f 2>/dev/null; ls >/dev/null 2>&1"}')"
expect "引用の中の > と rm は書く手でない" pass "$(call s1 Bash '{"command":"grep \"a > b; rm x\" f.txt"}')"
expect "注釈の中の rm は書く手でない" pass "$(call s1 Bash '{"command":"ls # rm -rf /"}')"
expect "gh pr view は通る" pass "$(call s1 Bash '{"command":"gh pr view 12"}')"
expect "割れない命令は通る" pass "$(call s1 Bash '{"command":"echo \"unterminated"}')"

# 命令の文に見えている python の書き込みは、 heredoc でも -c でも書く手
shell deny "heredoc の write_text" $'python3 - <<\'EOF\'\nfrom pathlib import Path\nPath("a").write_text("x")\nEOF'
shell deny "heredoc の write_bytes" $'python3 <<EOF\nimport pathlib\npathlib.Path("a").write_bytes(b"x")\nEOF'
shell deny "-c の open の w" 'python3 -c "open(\"a\", \"w\").write(\"x\")"'
shell deny "-c の open の mode=a" "cd /x && python3 -I -c 'open(\"a\", mode=\"a\")'"
shell deny "Path.open の w" $'uv run python - <<\'EOF\'\nfrom pathlib import Path\nwith Path("a").open("w") as handle:\n    handle.write("x")\nEOF'
shell deny "shutil.rmtree" "python3 -c 'import shutil; shutil.rmtree(\"a\")'"
shell deny "os.remove" "heavy-run --label x -- python3 -c 'import os; os.remove(\"a\")'"
shell deny "from os import remove" $'python3 - <<\'EOF\'\nfrom os import remove as drop\ndrop("a")\nEOF'
shell deny "Path.replace" "python3 -c 'from pathlib import Path; Path(\"a\").replace(\"b\")'"
shell deny "パイプで python に渡す heredoc" $'cat <<\'EOF\' | python3\nimport os\nos.unlink("a")\nEOF'
shell pass "python の読むだけの -c" "python3 -c 'print(open(\"a\").read().replace(\"w\", \"x\"))'"
shell pass "python の読むだけの heredoc (rb と文字列の中の write_text)" $'python3 - <<\'EOF\'\nimport sys\nsys.stdout.write("write_text(")\nprint("os.remove(x)", open("a", "rb").read())\nEOF'
shell pass "script の file の中の書き込みは見えないので通る" "python3 script.py --out a"
shell pass "送る本文の中の python の書き込みは書く手でない" $'tabs send ses_1 /dev/stdin <<\'EOF\'\nos.remove("a")\nEOF'
shell pass "python でない命令に渡す本文" $'grep -c x <<\'EOF\'\nimport os\nos.remove("a")\nEOF'

# Deck は読む語のほかは全部書く手
for verb in "run 1 --operator-said" "log 1 --what x" "notice add --title t" "calendar add t a b" "withdraw 2" "decide 2 --operator-said" \
            "provisional 1" "work 1" "labels add n --note x" "milestone add t --due d" "add task t" "frobnicate 1"; do
    shell deny "deck ${verb}" "tabs deck ${verb}"
done
shell deny "旗が先の deck の書き込み" "tabs deck --book personal log 1 --what x"
for verb in "mine" "review" "show 1" "record 1" "totals 1" "list --assignee me --state open" "order" "books" "labels" "milestone" \
            "milestone --state open" "proposals --check" "outlook" "notice list" \
            "calendar 2026-01-01T00:00:00+09:00 2026-01-02T00:00:00+09:00" \
            "labels 2>/dev/null" "labels --book personal" "--book personal mine" "add --help" ""; do
    shell pass "deck ${verb}" "tabs deck ${verb}"
done
shell pass "deck の読みの後ろのパイプ" "tabs deck milestone 2>&1 | head -5"

# ブラウザで押す・打つ・送る操作は書く手、 見る操作は通る
for action in left_click right_click double_click triple_click type key left_click_drag; do
    tool deny mcp__claude-in-chrome__computer "{\"action\":\"${action}\"}"
done
for action in screenshot scroll scroll_to zoom wait hover; do
    tool pass mcp__claude-in-chrome__computer "{\"action\":\"${action}\"}"
done
for name in form_input file_upload upload_image javascript_tool shortcuts_execute tabs_close_mcp gif_creator; do
    tool deny "mcp__claude-in-chrome__${name}"
done
for name in read_page get_page_text find navigate tabs_context_mcp tabs_create_mcp read_console_messages read_network_requests; do
    tool pass "mcp__claude-in-chrome__${name}"
done
tool pass mcp__claude-in-chrome__browser_batch '{"actions":[{"name":"navigate","input":{"url":"x"}},{"name":"computer","input":{"action":"screenshot"}}]}'
tool deny mcp__claude-in-chrome__browser_batch '{"actions":[{"name":"find","input":{}},{"name":"computer","input":{"action":"type","text":"x"}}]}'
tool deny mcp__claude-in-chrome__browser_batch '{"actions":"broken"}'

# ほかの mcp の道具は、 名前が読む語の物だけ通る
for name in mcp__claude_ai_Slack__slack_read_channel mcp__claude_ai_Slack__slack_search_public mcp__claude_ai_Claude_Docs__read \
            mcp__claude_ai_Claude_Docs__query mcp__claude_ai_Claude_Docs__guide mcp__plugin_claude-platform_docs__search_docs \
            mcp__plugin_claude-platform_docs__get_doc mcp__claude-code-remote__list_events mcp__notion__notion-fetch; do
    tool pass "${name}"
done
for name in mcp__claude_ai_Slack__slack_send_message mcp__claude_ai_Slack__authenticate \
            mcp__claude_ai_Google_Drive__complete_authentication mcp__claude_ai_Claude_Docs__update \
            mcp__claude_ai_Claude_Docs__batch mcp__claude_ai_Gmail__create_draft mcp__x__mark_as_read; do
    tool deny "${name}"
done

# 型の設定は、 書く手を持つ道具の全部でこの hook を呼ぶ
missed="$(python3 - "${HOOKS}/../../templates/claude-parent.json" "${HOOKS}/../lib" <<'PY'
import json, re, sys
sys.path.insert(0, sys.argv[2])
from answer_only import WRITING_TOOLS
entries = json.load(open(sys.argv[1], encoding="utf-8"))["settings"]["hooks"]["PreToolUse"]
matcher = next(entry["matcher"] for entry in entries if "answer_only_gate" in entry["hooks"][0]["command"])
names = sorted(WRITING_TOOLS) + ["Bash", "mcp__claude-in-chrome__computer", "mcp__claude_ai_Slack__slack_send_message"]
print(" ".join(name for name in names if not re.search(matcher, name)))
PY
)"
[ -z "${missed}" ] || { echo "FAIL 型の matcher が hook を呼ばない道具: ${missed}"; fails=$((fails + 1)); }

# 印の無い session は止まらない
expect "別の session は止まらない" pass "$(call s2 Edit '{"file_path":"/x/a.md"}')"

# 次の発話で解ける
say s1 "ありがとう。その場合は直して進めて"
expect "次の発話の後は Edit が通る" pass "$(call s1 Edit '{"file_path":"/x/a.md"}')"
say s1 "どう思う？"
expect "問いの発話では止まらない" pass "$(call s1 Edit '{"file_path":"/x/a.md"}')"
say s1 "待って"
expect "止める語の発話で再び止まる" deny "$(call s1 Edit '{"file_path":"/x/a.md"}')"
say s1 "じゃあ次はこれ"
expect "止める語でない発話で解ける" pass "$(call s1 Bash '{"command":"git commit -m x"}')"
stop s10
expect "印の無い session の turn の終わりは何もしない" pass "$(call s10 Edit '{"file_path":"/x/a.md"}')"
say s11 "なんでか答えて？"
say s12 "意味わからん"
[ -z "$(ls "${ANSWER_ONLY_STATE_DIR}" 2>/dev/null)" ] || { echo "FAIL 問いと分からないの発話が file を置く: $(ls "${ANSWER_ONLY_STATE_DIR}")"; fails=$((fails + 1)); }

# 分からないと言う発話と、 疑問形の記号の発話は、 答えだけを求める発話と読むが手は止めない
for said in "意味わからん" "この表は意味がわからんね" "画面がわけわからん状態" "中身がよくわからん" "仕組みがわからない" "順番がわかんない" \
            "意味不明" "なんで進むんだ" "なんで勝手に進めてんの" "並列化はもう入れてるのか確認したかっただけ?" "動画に関してはどうですか？" \
            "これ直して進めて、 できる?" "https://example.com/a?b=1 は開ける？" "https://example.com/aは開ける?" "これ見た https://example.com/a?" \
            "答えてまず。その上で入れて" "答えを先に、それから直して" "まずは答えて" "これ直して。 でも先に答えて" "なんで止まるの？" \
            "全部やれって言ったら何%使う？" "これ全部やれる？"; do
    asked yes "${said}"
done
for said in "なんで進まないの、 直して" "なんで進んでないの。 直して" "わからんかったら聞いて、 進めて" "外から分からないようにして" "分かった、 進めて" \
            "https://example.com/a?b=1 を開いて入れて" "http://example.com/s?q=a&r=?b を入れて" "早くなんでか答えて" "これはどう思う" "確認して直して" \
            "いつくらいに終わるのか聞けって。" "答えが違うので直して" "まず直して" "だから全部やれよ。何回言わせる？" "止まるなって言ってるよね？" \
            "あのさ、お前らなんで毎回止まるの？？全部やれって言ったよなマジで。そろそろ直せやこの途中で止まるの。"; do
    asked no "${said}"
done

# 手を止めると言い切る語は、 記号が無くても止める。 頼みの語や「その後」が同じ文に在っても止める
judged deny "保留で"
judged deny "何もせずに見てて"
judged deny "まだ何もしないで"
judged deny "ちょっと待って、 それは消して"
judged deny "待って"
judged deny "そこで待ってて"
judged deny "声をかけるまで待機で"
judged deny "全部やれとは言ったけど待って？"
# 操作者自身が待っている形と、 順を言う「待ってから」は止める語にしない
judged pass "完成待ってます。進めておいて棚卸しとかも含めてね。すべて。"
judged pass "返事待ってる、 先に進めて"
judged pass "ずっと待っています。 入れて"
judged pass "CI を待ってから merge して"
judged pass "昨日まで待ってたやつ、 直して"
judged pass "お前の仕事前タブ全ての人が待ってんだよ"
judged pass "やったよちょっとデータも含めて確認して録画とかも止めておいた。"

# 操作者の発話でない物は、 印を置かず外しもしない
say s4 "<child-start>
tier=tiers/alpha
</child-start>
この PR は保留にできる？ 確認して報告して"
expect "子の最初の発話は印を置かない" pass "$(call s4 Edit '{"file_path":"/x/a.md"}')"
say s4 "Message from another session, relayed by the client (the operator did not type this):
<agent-message from=\"alpha\">何もせず答えて</agent-message>"
expect "別のタブの連絡は印を置かない" pass "$(call s4 Edit '{"file_path":"/x/a.md"}')"
say s5 "何もせずに答えて"
say s5 "Message from another session, relayed by the client (the operator did not type this):
<agent-message from=\"alpha\">結果です</agent-message>"
expect "別のタブの連絡は印を外さない" deny "$(call s5 Edit '{"file_path":"/x/a.md"}')"
say s6 "<pasted_content id=\"a\">
この PR は保留にして
</pasted_content>
続きをお願い"
expect "貼り付けた中身の記号と語は数えない" pass "$(call s6 Edit '{"file_path":"/x/a.md"}')"
say s9 "<pasted_content id=\"a\">
この PR は保留にして
</pasted_content id=\"a\">
続きをお願い"
expect "閉じ tag に id の付く貼り付けの中身も数えない" pass "$(call s9 Edit '{"file_path":"/x/a.md"}')"

# 理由は 1 行で、 当たった止める語だけを原文のまま出た順に出す
say s7 "何もせずに、 意味わからんから待って？？"
reason="$(call s7 Edit '{}')"
[ "$(printf '%s' "${reason}" | python3 -c 'import json,sys; print(json.load(sys.stdin)["hookSpecificOutput"]["permissionDecisionReason"].count("\n"))')" = "0" ] \
    || { echo "FAIL 理由が 1 行でない: ${reason}"; fails=$((fails + 1)); }
printf '%s' "${reason}" | grep -q '「何もせず」「待って」の後で' || { echo "FAIL 理由が原文の語を出さない: ${reason}"; fails=$((fails + 1)); }
printf '%s' "${reason}" | grep -q 'tabs send <宛先> /dev/stdin' || { echo "FAIL 理由が本文の渡し方を出さない: ${reason}"; fails=$((fails + 1)); }

# --- 次の操作者の発話まで持ち続ける印 ---
RELAY=$'Message from another session, relayed by the client (the operator did not type this):\n<agent-message from="alpha" session="ses_a">\n結果です\n</agent-message>'
NOTIFIED=$'<task-notification>\n<task-id>b1</task-id>\n</task-notification>'
CLOSE=$'Automatic session rollover, sent by the client (the operator did not type this):\n<session-rollover phase="close" reason="threshold">\n締めてください\n</session-rollover>'
STARTED=$'Automatic session rollover, sent by the client (the operator did not type this):\n<session-rollover phase="start" mode="continue">\n続き\n</session-rollover>'

# held <deny|pass> <case> <session> <prompt_id>: その turn の Edit 1 回
held() {
    expect "$2" "$1" "$(call "$3" Edit '{}' "$4")"
}

say h1 "待って"
held deny "持ち続ける印の turn は止まる" h1 p1
stop h1 p1
held deny "持ち続ける印は turn が閉じても外れない" h1 p2
say h1 "${RELAY}"
held deny "別のタブの連絡で開いた turn も止まる" h1 p3
stop h1 p3
say h1 "${NOTIFIED}"
held deny "知らせで開いた turn も止まる" h1 p4
printf '%s' "$(call h1 Edit '{}' p4)" | grep -q '操作者の次の発話で解けます' \
    || { echo "FAIL 持ち続ける印の理由が、 次の発話で解けると言わない"; fails=$((fails + 1)); }
expect "持ち続ける間も別のタブに訊く tabs send は通る" pass "$(call h1 Bash '{"command":"tabs send ses_1 /tmp/a.md"}' p4)"
expect "持ち続ける間も図は出せる" pass "$(call h1 mcp__easel__chart '{}' p4)"
say h1 "ありがとう、 続けて"
held pass "操作者の次の発話で外れる" h1 p5
say h1 "保留"
say h1 "これはどう？"
held pass "次の発話が問いだけなら外れる" h1 p6

# 持ち続ける語
for said in "何もせず" "何もしないで" "それは保留" "ちょっと待って" "声をかけるまで待機" "勝手に動くな" "勝手に送るな" "一回止まれ" \
            "マジで止まれ 1回" "直す気がないならマジで止まれ" "だったら待って" "そしたら待って" "よかったら待って" "できたら待って" \
            "俺が言うまで待って" "終わったら教えて。 でも今は待って"; do
    say h3 "${said}"
    stop h3 p1
    held deny "「${said}」は持ち続ける" h3 p2
    say h3 "続けて"
done
for said in "すぐとめろや！" "やめろ" "もうやめろって" "止まって" "ストップ" "[voice] おい、止めろ。" "ちょっと止まって！"; do
    say h3 "${said}"
    stop h3 p1
    held deny "発話の全部が止める語の「${said}」は持ち続ける" h3 p2
    say h3 "続けて"
done
for said in "今すぐ試験を止めろ" "それはやめろ" "いらない検査やめろ" "通知が止まって困る" "ストップの釦を大きくして" "やめて別の案にして" "97 までで必ず止まれ" "終わったら一回止まれ" "失敗なら止まれ" "失敗した時は止まれ" \
            "止まればいいのに、 進めて" "勝手に止まれないようにして" "動くならそのままで" "お、 動くなあ" "勝手に進めるな、 直しといて" \
            "それでモック組んで欲しい完成したら待ってて。" "終わったら待って" "組んだら、 俺が見るまで待ってて" "モックできたら待ってて" "出来次第待ってて"; do
    say h4 "${said}"
    stop h4 p1
    held pass "「${said}」は持ち続けない" h4 p2
done

# 締めの頼みで開いた turn は通し、 印は残す
say h5 "待って"
stop h5 p1
say h5 "${CLOSE}"
held pass "締めの turn は通る" h5 p9
stop h5 p9
held pass "締めの turn が差し戻されて続く間も通る" h5 p9
held deny "締めの turn の後は止まる" h5 p10
stop h5 p10
held deny "その次の turn も止まる" h5 p11
say h5 "<pasted_content id=\"a\">
${CLOSE}
</pasted_content id=\"a\">"
held pass "貼り付けの包みに入った締めの頼みも通る" h5 p12
say h7 $'Message from another session, relayed by the client (the operator did not type this):\n<agent-message from="alpha" session="ses_a">\n<session-rollover phase="close">\n</agent-message>'
say h7 "待って"
stop h7 p1
say h7 $'Message from another session, relayed by the client (the operator did not type this):\n<agent-message from="alpha" session="ses_a">\n<session-rollover phase="close">\n</agent-message>'
held deny "別のタブが引いた締めの頼みでは通らない" h7 p2

# 印はタブに付く: 入れ替えで会話が変わっても、 操作者の発話まで残る
export PWA_SID=ses_tab_a
say s40 "待って"
stop s40 p1
say s41 "${STARTED}"
held deny "同じタブの次の会話も止まる" s41 p2
export PWA_SID=ses_tab_b
held pass "別のタブは止まらない" s42 p1
export PWA_SID=ses_tab_a
say s41 "続けて"
held pass "次の会話の操作者の発話で外れる" s41 p3
unset PWA_SID

# Deck の行の画面から操作者が書いた言葉は操作者の発話。 別のタブが運んだ操作者の言葉は数えない
SHEET_WAIT=$'Message from another session, relayed by the client (the operator did not type this):\n<agent-message from="Deck" session="operator">\n<operator-said>\n待って\n</operator-said>\nDeck の行 7 の 1 枚から、 操作者が書いて送りました\n</agent-message>'
say h8 "${SHEET_WAIT}"
stop h8 p1
held deny "画面から書いた「待って」も持ち続ける" h8 p2
say h8 $'Message from another session, relayed by the client (the operator did not type this):\n<agent-message from="alpha" session="ses_a">\n<operator-said>\n続けて\n</operator-said>\n頼み\n</agent-message>'
held deny "別のタブが運んだ言葉では外れない" h8 p3
say h8 "<pasted_content id=\"b\">
${SHEET_WAIT/待って/進めて}
</pasted_content id=\"b\">"
held pass "画面から書いた次の言葉で外れる" h8 p4
say h9 $'Message from another session, relayed by the client (the operator did not type this):\n<agent-message from="alpha" session="ses_a">\n<operator-said>\n待って\n</operator-said>\n頼み\n</agent-message>'
held pass "別のタブが運んだ「待って」では印を置かない" h9 p1
say h10 "${RELAY}

待って"
held deny "封筒の後ろに打った言葉も数える" h10 p1
say h11 "待って"
say h11 "<pasted_content id=\"c\">
ログの写し
</pasted_content id=\"c\">"
held pass "貼り付けだけの操作者の発話でも外れる" h11 p1

# Deck の行の画面で長く書いた言葉は、 貼り付けの包みに入っても操作者の言葉
say h14 "<pasted_content id=\"d\">
1 行目
待って
[Deck の行の画面から personal#7]
</pasted_content id=\"d\">"
held deny "行の画面から長く書いた「待って」も数える" h14 p1
say h15 "続けて
[Deck の行の画面から personal#7]"
held pass "行の画面からの頼みでは止まらない" h15 p1

# 印は古くなっても消えない
say h12 "待って"
python3 - "${ANSWER_ONLY_STATE_DIR}" <<'PY'
import os, sys, time
for name in os.listdir(sys.argv[1]):
    os.utime(os.path.join(sys.argv[1], name), (time.time() - 30 * 86400,) * 2)
PY
say h13 "保留"
held deny "日が経っても持ち続ける印は残る" h12 p1

# 読めない入力と壊れた印は黙る
expect "壊れた入力は通る" pass "$(printf 'not json' | python3 "${HOOKS}/answer_only_gate.py")"
printf 'not json' | python3 "${HOOKS}/answer_only_mark.py"
[ $? -eq 0 ] || { echo "FAIL 壊れた入力で発話の hook が止まった"; fails=$((fails + 1)); }
printf 'broken' > "${ANSWER_ONLY_STATE_DIR}/hold-s8.json"
expect "壊れた印は通る" pass "$(call s8 Edit '{"file_path":"/x/a.md"}')"

# 型の設定の行は、 印の file が無ければ python を起こさずに終わり、 在れば入口へ渡す。 `PWA_SID` の無い会話と、 file の名前が変わる id は渡す
LINE="$(python3 - "${HOOKS}/../../templates/claude-parent.json" <<'PY'
import json, sys
entries = json.load(open(sys.argv[1], encoding="utf-8"))["settings"]["hooks"]["PreToolUse"]
print(next(hook["command"] for entry in entries for hook in entry["hooks"] if "answer_only_gate" in hook["command"]))
PY
)"
REAL_PYTHON="$(command -v python3)"
mkdir -p "${WORK}/bin"
printf '#!/bin/sh\necho "$@" >> "%s/started"\nexec "%s" "$@"\n' "${WORK}" "${REAL_PYTHON}" > "${WORK}/bin/python3"
chmod +x "${WORK}/bin/python3"
# wired <case> <yes|no: python を起こす> <deny|pass> <env の指定…>: 設定の行に Edit の payload を 1 回渡す
wired() {
    local what="$1" starts="$2" want="$3" out got
    shift 3
    rm -f "${WORK}/started"
    out="$(printf '{"hook_event_name":"PreToolUse","session_id":"w1","prompt_id":"p","tool_name":"Edit","tool_input":{}}' \
        | env -u PWA_SID -u ANSWER_ONLY_STATE_DIR -u AGENT_PLATFORM_ROOT "$@" PATH="${WORK}/bin:${PATH}" \
            HOME="${WORK}/home" AGENT_ROOT="${HOOKS}/../.." /bin/sh -c "${LINE}")"
    got=no; [ -e "${WORK}/started" ] && got=yes
    [ "${got}" = "${starts}" ] || { echo "FAIL 配線 ${what}: python を起こす want=${starts} got=${got}"; fails=$((fails + 1)); }
    expect "配線 ${what}" "${want}" "${out}"
}
# held_in <置き場> <env の指定…>: 「待って」を発話の hook に渡して、 その置き場に印を置く
held_in() {
    local directory="$1"
    shift
    printf '{"hook_event_name":"UserPromptSubmit","session_id":"w1","prompt":"待って"}' \
        | env -u PWA_SID -u ANSWER_ONLY_STATE_DIR -u AGENT_PLATFORM_ROOT HOME="${WORK}/home" "$@" \
            python3 "${HOOKS}/answer_only_mark.py"
    ls "${directory}"/hold-*.json >/dev/null 2>&1 || { echo "FAIL 配線: 印が ${directory} に無い"; fails=$((fails + 1)); }
}
wired "印が無い" no pass PWA_SID=ses_w ANSWER_ONLY_STATE_DIR="${WORK}/w1"
held_in "${WORK}/w1" PWA_SID=ses_w ANSWER_ONLY_STATE_DIR="${WORK}/w1"
wired "印が在る" yes deny PWA_SID=ses_w ANSWER_ONLY_STATE_DIR="${WORK}/w1"
wired "別のタブの印" no pass PWA_SID=ses_other ANSWER_ONLY_STATE_DIR="${WORK}/w1"
held_in "${WORK}/root/state/answer-only" PWA_SID=ses_w AGENT_PLATFORM_ROOT="${WORK}/root"
wired "器の置き場の印" yes deny PWA_SID=ses_w AGENT_PLATFORM_ROOT="${WORK}/root"
held_in "${WORK}/home/.local/state/agent-answer-only" PWA_SID=ses_w
wired "家の置き場の印" yes deny PWA_SID=ses_w
wired "PWA_SID が無い会話は渡す" yes pass ANSWER_ONLY_STATE_DIR="${WORK}/w2"
held_in "${WORK}/w3" PWA_SID='ses w/x' ANSWER_ONLY_STATE_DIR="${WORK}/w3"
wired "file の名前が変わる id は渡す" yes deny PWA_SID='ses w/x' ANSWER_ONLY_STATE_DIR="${WORK}/w3"

[ "${fails}" -eq 0 ] && echo "test-answer-only-gate: all passed"
exit "${fails}"
