#!/bin/bash
# .tooling/lib/usage_records.py が、 会話の記録 1 本を窓を変えて何度読んでも 1 回しか開かず、 数える応答は窓ごとに今までと同じである事の test。 7 日枠の行の file は 1 つの process の中で 1 回だけ開き、 途中で足された行は次の process が読む事 (`plan_run.py budget` の 1 回でも 1 回だけ開く事)。
# 次の process は disk の控えを返して記録を開かず、 控えが壊れた・形が違う・書けない、 記録が伸びた・行の途中まで書かれた・消えた時も、 値が記録を読んだ時と同じである事。
# 窓の外で出た同じ応答の行は、 窓の中の行を数える (= 先に 1 つへ畳まない) 事、 file が育ったら読み直して足す事も確かめる。
# 作り物の HOME に会話の記録を 1 本置き、 helpers/usage_records_probe.py が窓を変えて読んだ結果を出す。
#
#   bash .tooling/tests/test-usage-records-cache.sh
set -uo pipefail

TESTS="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
LIB="$(cd "${TESTS}/../lib" && pwd)"
T="$(mktemp -d)"
trap 'rm -rf "${T}"' EXIT
pass=0
fail=0
export HOME="${T}/home"
export AGENT_PLATFORM_ROOT="${T}/platform"
unset CLAUDE_CONFIG_DIR
RECORD="${HOME}/.claude/projects/-Users-x-agents-alpha/s1.jsonl"
mkdir -p "$(dirname "${RECORD}")" "${AGENT_PLATFORM_ROOT}"

answer() { # <id> <ISO の時刻> <出力 token>   (= 出力 100 万 token は 5$)
    echo "{\"type\": \"assistant\", \"timestamp\": \"$2\", \"message\": {\"id\": \"$1\", \"model\": \"m-test\", \"usage\": {\"output_tokens\": $3, \"service_tier\": \"standard\"}}}" >> "${RECORD}"
}
# 同じ id "d" の行が、 窓の外 (時刻 500) と中 (時刻 1800) に 1 本ずつ在る
answer d 1970-01-01T00:08:20+00:00 200000     # 500: 1$
answer a1 1970-01-01T00:16:40+00:00 1000000   # 1000: 5$
answer d 1970-01-01T00:30:00+00:00 400000     # 1800: 2$
answer a2 1970-01-01T00:33:20+00:00 2000000   # 2000: 10$

out="$(python3 "${TESTS}/helpers/usage_records_probe.py" "${LIB}" "${RECORD}" 2>&1)"
check() { # <名前> <行>
    if grep -qxF -- "$2" <<< "${out}"; then pass=$((pass + 1)); else fail=$((fail + 1)); echo "FAIL $1: wanted '$2'"; echo "${out}" | sed 's/^/    /'; fi
}
check "the whole window counts the first row of a repeated answer" "wide n=3 cost=16.0000"
check "a repeated answer whose first row is before the window counts the row inside it" "narrow n=2 cost=12.0000"
check "a window that ends early leaves the later rows out" "until n=2 cost=6.0000"
check "three windows open the record once" "opens_after_3_windows 1"
check "the same window again opens it no more" "opens_after_again 1"
check "a record that grew is counted with its new row" "grown n=4 cost=21.0000"
check "a record that grew is read again" "opens_after_growth 2"
check "the 7-day limit rows are read from the file once however often they are asked for" "limit_rows 1 1"
check "the limit file was opened once for those reads" "limit_opens 1"
check "a caller that empties the list it got does not empty what is kept" "limit_rows_after_caller_clears 1"
check "a process keeps the limit rows it read first when the file grows" "limit_rows_grown_in_same_process 1"
check "the grown limit file is not opened again" "limit_opens_after_growth 1"
out="$(python3 "${TESTS}/helpers/usage_records_probe.py" "${LIB}" "${RECORD}" limit 2>&1)"
check "a new process reads the rows that were added" "limit_rows_in_new_process 2"

# ここから先は別の process が読む。 控えは上の流しが置いた物
STORE="${AGENT_PLATFORM_ROOT}/state/token-usage/usage-rows"
again() { python3 "${TESTS}/helpers/usage_records_probe.py" "${LIB}" "${RECORD}" read 2>&1; }
is() { # <名前> <期待する行>
    out="$(again)"
    check "$1" "$2"
}
entry() { ls "${STORE}"/*.json; }
is "a new process answers from the kept rows without opening the record" "n=4 cost=21.0000 opens=0"
echo 'not json' > "$(entry)"
is "a broken entry is read over from the record" "n=4 cost=21.0000 opens=1"
is "the broken entry was replaced" "n=4 cost=21.0000 opens=0"
head -c 60 "$(entry)" > "${T}/half" && cp "${T}/half" "$(entry)"
is "an entry cut short is read over" "n=4 cost=21.0000 opens=1"
python3 -c 'import json,sys;p=sys.argv[1];d=json.load(open(p));d["groups"]=[["a1","m-test",{},"",["soon"]]];json.dump(d,open(p,"w"))' "$(entry)"
is "an entry whose rows have another shape is read over" "n=4 cost=21.0000 opens=1"
python3 -c 'import json,sys;p=sys.argv[1];d=json.load(open(p));d["format"]=0;d["groups"]=[];json.dump(d,open(p,"w"))' "$(entry)"
is "an entry of another format is read over" "n=4 cost=21.0000 opens=1"
line='{"type": "assistant", "timestamp": "1970-01-01T01:00:00+00:00", "message": {"id": "h", "model": "m-test", "usage": {"output_tokens": 1000000}}}'
printf '%s' "${line:0:70}" >> "${RECORD}"
is "a record that ends in half a line counts the whole lines only" "n=4 cost=21.0000 opens=1"
printf '%s\n' "${line:70}" >> "${RECORD}"
is "the line that was completed is counted" "n=5 cost=26.0000 opens=1"
touch "${STORE}/gone.json" && touch -t 200001010000 "${STORE}/gone.json"
is "the kept rows are still answered after an old entry is dropped" "n=5 cost=26.0000 opens=0"
check_true() { if "${@:2}"; then pass=$((pass + 1)); else fail=$((fail + 1)); echo "FAIL $1"; fi; }
check_true "an entry older than the keeping span is removed" test ! -e "${STORE}/gone.json"
rm -r "${STORE}" && : > "${STORE}"
is "a store that cannot be written still answers from the record" "n=5 cost=26.0000 opens=1"
rm "${STORE}"
again > /dev/null
rm "${RECORD}"
is "a record that is gone is not counted from its kept rows" "n=0 cost=0.0000 opens=0"

# budget 1 回の間に 7 日枠の行の file が伸び続けても、開くのは 1 回だけ。同じ応答を持つ記録を 2 本置き、行を 2 か所以上から引かせる
answer a1 1970-01-01T00:20:00+00:00 1000000
cp "${RECORD}" "$(dirname "${RECORD}")/s2.jsonl"
echo '{"timestamp": 1100, "account_id": "personal", "seven_day_pct": 10, "seven_day_resets_at": 605800}' > "${AGENT_PLATFORM_ROOT}/state/statusline/rate-limits.jsonl"
mkdir -p "${T}/ledgers"
printf '[[plans]]\nname = "p"\nstart = 1970-01-01T00:16:40+00:00\ncap_pct = 40\nagents = ["alpha"]\n' > "${T}/ledgers/personal.toml"
: > "${T}/plan-run.toml"
printf '[models.m-test]\noutput = 5.0\n' > "${T}/prices.toml"
out="$(python3 "${TESTS}/helpers/usage_records_probe.py" "${LIB}" "${RECORD}" budget "${LIB}/../work/plan_run.py" \
    --config "${T}/plan-run.toml" --prices "${T}/prices.toml" budget 2>&1)"
check_true "the budget line comes out" grep -q '^plan_budget(personal): p 公式 ' <<< "${out}"
check "one budget run opens the limit file once" "limit_opens_in_budget 1"

echo "test-usage-records-cache: ${pass} passed, ${fail} failed"
[ "${fail}" -eq 0 ]
