#!/bin/bash
# test-pr-land-wait.sh - what pr-land.sh says about the seconds it waited for checks, and how a wait ends when no check
# is ever reported: an unreadable workflow folder, a conflicting PR, a PR number the repository does not have.
# shellcheck source=helpers/pr_land_fixture.sh
. "$(dirname "$0")/helpers/pr_land_fixture.sh"

# --- 検査を待った秒を、 通った行と落ちた行に出し、 60 秒を超えた時だけ長くかかった検査を 3 本まで言う ---
# (= 待った秒は作り物の時計で作る: clock の file の 1 行目が待ち始め、 2 行目が待ち終わり)
durations() {   # durations <名前>=<秒>... : 場面の durations の file を、 全部が同じ時刻に始まって秒だけ違う検査の一覧にする
    python3 - "${FAKE_GH}/durations" "$@" <<'PY'
import json, sys
from datetime import datetime, timedelta, timezone
start = datetime(2026, 12, 14, tzinfo=timezone.utc)
checks = []
for each in sys.argv[2:]:
    name, seconds = each.rsplit("=", 1)
    checks.append({"name": name, "startedAt": start.isoformat().replace("+00:00", "Z"),
                   "completedAt": (start + timedelta(seconds=int(seconds))).isoformat().replace("+00:00", "Z")})
open(sys.argv[1], "w").write(json.dumps(checks))
PY
}
asked_seconds() { grep -c startedAt "${FAKE_GH}/calls"; }
LONGEST="the checks that took longest:"
UNREAD="the checks' own seconds could not be read"

scene wait-short yes "${PASS}"
printf '%s\n' 100 130 > "${FAKE_GH}/clock"; durations gates=30
out="$(land 7)"; code=$?
check "検査が通った行に待った秒を足し、 60 秒以下なら内訳を出さず、 検査ごとの秒も頼まない (exit ${code}): ${out}" \
    "$([ "${code}" -eq 0 ] && [ "$(merged)" = 1 ] && [[ "${out}" == *"pr-land: #7 checks passed (1) after 30s"* ]] \
        && [[ "${out}" != *"${LONGEST}"* ]] && [[ "${out}" != *"${UNREAD}"* ]] && [ "$(asked_seconds)" = 0 ]; echo $?)"
check "待った秒を merge の記録に書く" "$([ "$(tail -n 1 "${RECORDS}/pr-land.jsonl" | python3 -c 'import json, sys; print(json.load(sys.stdin)["checks_wait_sec"])')" = 30 ]; echo $?)"

scene wait-edge yes "${PASS}"
printf '%s\n' 0 60 > "${FAKE_GH}/clock"; durations gates=60
out="$(land 7)"; code=$?
check "ちょうど 60 秒なら内訳を出さない (exit ${code}): ${out}" \
    "$([ "${code}" -eq 0 ] && [[ "${out}" == *"checks passed (1) after 60s"* ]] && [[ "${out}" != *"${LONGEST}"* ]] && [ "$(asked_seconds)" = 0 ]; echo $?)"

scene wait-long yes "${PASS}"
printf '%s\n' 0 61 > "${FAKE_GH}/clock"; durations lint=12 build=50 unit=31 docs=3 slow=44
out="$(land 7)"; code=$?
check "60 秒を超えたら merge の後に、 長い順に 3 本だけ言う (exit ${code}): ${out}" \
    "$([ "${code}" -eq 0 ] && [ "$(merged)" = 1 ] \
        && [[ "${out}"$'\n' == *"pr-land: #7 checks passed (1) after 61s"$'\n'*"merged into main"*"pr-land: #7 ${LONGEST} build 50s, slow 44s, unit 31s"$'\n'* ]] && [[ "${out}" != *"lint 12s"* ]]; echo $?)"

scene wait-unread yes "${PASS}"
printf '%s\n' 0 200 > "${FAKE_GH}/clock"
out="$(land 7)"; code=$?
check "検査ごとの秒を読めない時は、 読めないと 1 行言って merge は進める (exit ${code}): ${out}" \
    "$([ "${code}" -eq 0 ] && [ "$(merged)" = 1 ] && [[ "${out}" == *"checks passed (1) after 200s"$'\n'*"merged into main"*"pr-land: #7 ${UNREAD}"* ]] && [[ "${out}" != *"${LONGEST}"* ]]; echo $?)"
scene wait-skipped yes "${PASS}"
printf '%s\n' 0 200 > "${FAKE_GH}/clock"
printf '%s' '[{"name":"skipped","startedAt":"0001-01-01T00:00:00Z","completedAt":"0001-01-01T00:00:00Z"},{"name":"queued","startedAt":"","completedAt":""},{"name":"odd","startedAt":"soon","completedAt":null}]' > "${FAKE_GH}/durations"
out="$(land 7)"; code=$?
check "走らなかった検査と読めない時刻の検査しか無ければ、 読めないと言って merge は進める (exit ${code}): ${out}" \
    "$([ "${code}" -eq 0 ] && [ "$(merged)" = 1 ] && [[ "${out}" == *"pr-land: #7 ${UNREAD}"* ]] && [[ "${out}" != *"${LONGEST}"* ]]; echo $?)"
scene wait-mixed yes "${PASS}"
printf '%s\n' 0 200 > "${FAKE_GH}/clock"
durations fast=7
python3 - "${FAKE_GH}/durations" <<'PY'
import json, sys
checks = json.load(open(sys.argv[1]))
checks.append({"name": "skipped", "startedAt": "0001-01-01T00:00:00Z", "completedAt": "0001-01-01T00:00:00Z"})
open(sys.argv[1], "w").write(json.dumps(checks))
PY
out="$(land 7)"
check "走らなかった検査は外し、 秒を読めた検査だけを言う: ${out}" "$([[ "${out}"$'\n' == *"pr-land: #7 ${LONGEST} fast 7s"$'\n'* ]] && [[ "${out}" != *"skipped"* ]]; echo $?)"

scene wait-red yes "[{\"bucket\":\"pass\",\"name\":\"lint\"},{\"bucket\":\"fail\",\"name\":\"gates\"}]"
printf '%s\n' 0 75 > "${FAKE_GH}/clock"; durations gates=70
out="$(land 7)"; code=$?
check "検査が落ちて止まる行にも待った秒を足す (exit ${code}): ${out}" \
    "$([ "${code}" -eq 1 ] && [ "$(merged)" = 0 ] && [[ "${out}" == *"a check failed on #7: gates after 75s (not merged)"* ]]; echo $?)"

# 既定の時計 (= date +%s) でも、 待った秒が整数で出る
scene wait-real yes "${PASS}"
out="$(AGENT_TIER=tiers/P0 PR_LAND_KICK="${WORK}/fake-kick" PR_LAND_PEER_KICK="${WORK}/fake-peer-kick" PR_LAND_GH="${WORK}/gh" PR_LAND_INTERVAL=0 bash "${LAND}" 7 2>&1)"; code=$?
check "時計を差し替えなければ本当の秒で測る (exit ${code}): ${out}" "$([ "${code}" -eq 0 ] && [[ "${out}" =~ checks\ passed\ \(1\)\ after\ [0-9]+s ]]; echo $?)"

# --- 検査が 1 つも登録されないまま: merge しない ---
scene never yes '[]'
rm -rf "${FAKE_GH}/wf"   # workflow の folder を読めない: 検査を作ると数えて待つ
out="$(TIMEOUT=2 land 7)"; code=$?
check "検査が 1 つも無いままなら merge しない (exit ${code}): ${out}" "$([ "${code}" -eq 1 ] && [ "$(merged)" = 0 ] && [[ "${out}" == *"no check was ever reported"* ]]; echo $?)"
check "workflow の folder を読めない時は待ち切り、 検査を作る workflow が在るかもしれないと案内する: ${out}" "$([[ "${out}" == *"a workflow here may run on a pull request"* ]]; echo $?)"

# --- 検査が 1 つも無く、 PR が base と衝突している: Actions ではなく衝突を案内する ---
scene dirty yes '[]'
echo DIRTY > "${FAKE_GH}/mergestate"
out="$(TIMEOUT=2 land 7)"; code=$?
check "衝突のある PR では衝突の解き方を案内し、 Actions の切り替えは出さない (exit ${code}): ${out}" "$([ "${code}" -eq 1 ] && [ "$(merged)" = 0 ] && [[ "${out}" == *"conflicts with its base"* ]] && [[ "${out}" != *"actions/permissions"* ]]; echo $?)"

# --- 今いる repo に無い PR 番号: 検査を待たずに止まる (= 別の repo の中で打った時) ---
scene missing yes '[]'
touch "${FAKE_GH}/missing"
out="$(TIMEOUT=600 land 9999)"; code=$?
check "無い PR 番号なら待たずに止まり、 repo を名指す (exit ${code}): ${out}" "$([ "${code}" -eq 1 ] && [ "$(merged)" = 0 ] && ! grep -q '^pr checks' "${FAKE_GH}/calls" && [[ "${out}" == *"this repository (o/r) has no #9999"* ]]; echo $?)"
echo PRIVATE > "${FAKE_GH}/visibility"; echo 0 > "${FAKE_GH}/workflows"
out="$(land 9999)"; code=$?
check "workflow の無い private の repo でも、 無い番号なら merge を頼まずに止まる (exit ${code}): ${out}" "$([ "${code}" -eq 1 ] && [ "$(merged)" = 0 ] && [[ "${out}" == *"has no #9999"* ]]; echo $?)"

finish
