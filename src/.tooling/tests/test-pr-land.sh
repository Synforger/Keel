#!/bin/bash
# test-pr-land.sh - the core of pr-land.sh: nothing is merged before the checks pass, only the awaited head is merged,
# a script rewritten during the wait still ends as it started, and a wrong use does nothing. The other scene groups are
# in test-pr-land-*.sh; all of them share helpers/pr_land_fixture.sh. One FAIL line for each failed case.
# shellcheck source=helpers/pr_land_fixture.sh
. "$(dirname "$0")/helpers/pr_land_fixture.sh"

# --- 先に載った検査が通っても、 先頭の run が走っている間は待つ (= 前の job が後から matrix の job を足す workflow) ---
scene matrix yes "${PASS}" "${PASS}" "${PASS}"
printf '%s\n' 1 1 0 > "${FAKE_GH}/runs"
out="$(land 7)"; code=$?
check "載った検査が通っても、 run が終わるまで待ってから merge する (exit ${code}): ${out}" \
    "$([ "${code}" -eq 0 ] && [ "$(merged)" = 1 ] && [ "$(before_merge | grep -c '^run list')" = 3 ]; echo $?)"

# --- 検査がまだ登録されていない → 走っている → 通った: 通ってから 1 回だけ merge する ---
# (= workflow は workflow_dispatch だけの 1 本と本文を読めない 1 本。 読めない本文は検査を作ると数え、 公開の repo でも止めずに待つ)
scene late yes '[]' '[]' "${PENDING}" "${PASS}"
printf 'on: workflow_dispatch\n' > "${FAKE_GH}/wf/ci.yml"; printf '%s\n' .github/workflows/ci.yml .github/workflows/gone.yml > "${FAKE_GH}/wf.list"
out="$(land 7)"; code=$?
check "検査が後から登録されても、 通るまで待ってから merge する (exit ${code}): ${out}" "$([ "${code}" -eq 0 ] && [ "$(merged)" = 1 ]; echo $?)"
check "検査がまだ無い時に workflow を 1 回だけ数え、 本文を読めない workflow は検査を作ると数えて待つ" "$([ "$(grep -c '^api repos/{owner}/{repo}/contents/.github/workflows ' "${FAKE_GH}/calls")" = 1 ] && grep -q '^api repos/{owner}/{repo}/contents/.github/workflows/gone.yml ' "${FAKE_GH}/calls"; echo $?)"
check "merge の前に検査を 4 回見ている" "$([ "$(before_merge | grep -c '^pr checks')" = 4 ] && [ "$(grep -m1 -E "${MERGE_CALL}" "${FAKE_GH}/calls")" = "api -X PUT repos/{owner}/{repo}/pulls/7/merge -f merge_method=squash -f sha=${OLD}" ]; echo $?)"
check "着地した PR と commit を言う" "$([[ "${out}" == *"#7 merged into main (${MERGE:0:7})"* ]]; echo $?)"
landed="$(tail -n 1 "${RECORDS}/pr-land.jsonl" 2>/dev/null)"
check "merge したら待った秒と緑を読んだ時刻と先頭から merge までの秒と打った階層を 1 行書く: ${landed}" "$(python3 -c '
import json, re, sys
r = json.loads(sys.argv[1])
want = {"merge_commit": sys.argv[2], "pr": 7, "push_to_merge_sec": 600, "repo": "o/r", "tier": "tiers/P0", "ts": "2026-12-07T05:10:00Z"}
passed = re.fullmatch(r"\d{4}-\d\d-\d\dT\d\d:\d\d:\d\dZ", r.pop("passed_at", ""))
sys.exit(0 if passed and isinstance(r.pop("checks_wait_sec"), int) and r == want else 1)' "${landed}" "${MERGE}" 2>/dev/null; echo $?)"
check "public の repo では全部の試験を起動しない" "$([ ! -f "${FAKE_TASK_LOG}" ] && [[ "${out}" != *"full test run"* ]]; echo $?)"
check "gh の操作を別の repo へ向けない (= repo を名指さなければ GH_REPO は空)" "$([ ! -f "${FAKE_GH}/repos" ]; echo $?)"

# --- 検査が終わらない: merge しない ---
scene slow yes "${PENDING}"
out="$(TIMEOUT=2 land 7)"; code=$?
check "検査が終わらないなら merge しない (exit ${code})" "$([ "${code}" -eq 1 ] && [ "$(merged)" = 0 ] && [[ "${out}" == *"did not finish"* ]]; echo $?)"

# --- 検査が落ちた: merge しない ---
for bucket in fail cancel; do
    scene "red-${bucket}" yes "[{\"bucket\":\"pass\",\"name\":\"lint\"},{\"bucket\":\"${bucket}\",\"name\":\"gates\"}]"
    out="$(land 7 --tag v9.9.9)"; code=$?
    check "検査が ${bucket} なら merge も tag もしない (exit ${code}): ${out}" "$([ "${code}" -eq 1 ] && [ "$(merged)" = 0 ] && [[ "${out}" == *"a check failed on #7: gates"* ]] && [ -z "$(git tag -l v9.9.9)" ]; echo $?)"
done

# --- the head that is merged is the head whose checks were awaited ---
scene head-moves yes "${PENDING}" "${PASS}"
echo "${MERGE}" > "${FAKE_GH}/moves"
out="$(land 7 --tag v4.0.0)"; code=$?
check "a head that moved during the wait is not merged (exit ${code}): ${out}" "$([ "${code}" -eq 1 ] && [ "$(merged)" = 0 ] && [[ "${out}" == *"the head of #7 moved"* ]] && [ -z "$(git tag -l v4.0.0)" ]; echo $?)"
scene head-named-wrong yes "${PASS}"
out="$(land 7 --match-head "${MERGE}")"; code=$?
check "another head than the named one is refused before the wait (exit ${code}): ${out}" "$([ "${code}" -eq 1 ] && [ "$(merged)" = 0 ] && ! grep -q '^pr checks' "${FAKE_GH}/calls" && [[ "${out}" == *"not the named"* ]]; echo $?)"
scene head-named yes "${PASS}"
out="$(land 7 --match-head "${OLD}")"; code=$?
check "the named head is merged (exit ${code}): ${out}" "$([ "${code}" -eq 0 ] && [ "$(merged)" = 1 ]; echo $?)"

# --- 検査を待つ間に台本の file が書き換わる (= 別のタブの直し・型の取り込み): 始めた時の中身のまま merge まで終わる ---
mkdir -p "${WORK}/copy/work"
cp -R "$(dirname "${LAND}")/../lib" "${WORK}/copy/lib"
cp "${LAND}" "$(dirname "${LAND}")/merge_full_run.py" "${WORK}/copy/work/"
scene rewritten yes "${PENDING}" "${PASS}"
echo "${WORK}/copy/work/pr-land.sh" > "${FAKE_GH}/rewrite"
out="$(LAND="${WORK}/copy/work/pr-land.sh" land 7)"; code=$?
check "待つ間に台本の file が書き換わっても、 始めた時の中身で merge まで終わる (exit ${code}): ${out}" \
    "$([ "$(head -n 1 "${WORK}/copy/work/pr-land.sh")" = "exit 97" ] && [ "${code}" -eq 0 ] && [ "$(merged)" = 1 ] \
        && [[ "${out}" == *"#7 merged into main (${MERGE:0:7})"* ]]; echo $?)"

# --- 使い方の誤り ---
scene usage yes "${PASS}"
for args in "" "--squash" "seven" "7 --rebase" "7 --tag" "7 --subject" "7 --body-file" "7 --body-file /nonexistent/body" "7 --match-head" "7 --match-head abc123"; do
    # shellcheck disable=SC2086
    land ${args} >/dev/null; code=$?
    check "使い方の誤りは何もせずに返す: '${args}' (exit ${code})" "$([ "${code}" -eq 2 ] && [ "$(merged)" = 0 ]; echo $?)"
done

finish
