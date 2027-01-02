#!/bin/bash
# test-pr-land-skipped.sh - pr-land.sh waits through skipped checks and unread runs, and in a private repo that skips
# every run it says no check ran before it merges.
# shellcheck source=helpers/pr_land_fixture.sh
. "$(dirname "$0")/helpers/pr_land_fixture.sh"

# --- 先頭の run の読みが落ちた (= API の上限): 「走っている物は無い」 と読まずに訊き直す ---
scene runs-unread yes "${PASS}"
printf '%s\n' unread 1 0 > "${FAKE_GH}/runs"
out="$(land 7)"; code=$?
check "run の読みが落ちた回は通ったと読まず、 読めてから merge する (exit ${code}): ${out}" \
    "$([ "${code}" -eq 0 ] && [ "$(merged)" = 1 ] && [ "$(before_merge | grep -c '^run list')" = 3 ]; echo $?)"

# --- 載っているのが飛ばした検査だけ: まだ登録されていないと読んで待つ ---
SKIPPED='[{"bucket":"skipping","name":"gates"}]'
scene skipped-first yes "${SKIPPED}" "${SKIPPED}" '[{"bucket":"skipping","name":"gates"},{"bucket":"pass","name":"gates (1/2)"}]'
out="$(land 7)"; code=$?
check "飛ばした検査だけの間は待ち、 通った検査が載ってから merge する (exit ${code}): ${out}" \
    "$([ "${code}" -eq 0 ] && [ "$(merged)" = 1 ] && [ "$(before_merge | grep -c '^pr checks')" = 3 ]; echo $?)"
scene skipped-only yes "${SKIPPED}"
out="$(TIMEOUT=2 land 7)"; code=$?
check "飛ばした検査だけのまま上限に達したら merge せず、 そう言う (exit ${code}): ${out}" \
    "$([ "${code}" -eq 1 ] && [ "$(merged)" = 0 ] && [[ "${out}" == *"only skipped checks were reported on #7"* ]]; echo $?)"

# --- private の repo で、 workflow が自分を飛ばす: 走る検査は来ないので、 通ったとは言わずに merge する ---
run_of() { printf '{"status":"%s","conclusion":"%s","event":"%s"}' "$1" "$2" "$3"; }
PUSH_SKIPPED="$(run_of completed skipped push)"; PULL_SKIPPED="$(run_of completed skipped pull_request)"
scene private-skipped yes "${SKIPPED}"
echo PRIVATE > "${FAKE_GH}/visibility"; echo "[${PULL_SKIPPED},${PUSH_SKIPPED}]" > "${FAKE_GH}/head-runs"
out="$(TIMEOUT=2 land 7)"; code=$?
check "private の repo で run が全部飛ばされて終わっていれば、 走った検査は無いと言って merge する (exit ${code}): ${out}" \
    "$([ "${code}" -eq 0 ] && [ "$(merged)" = 1 ] && [[ "${out}" == *"#7 no check ran: this private repo skips every workflow run"* ]] && [[ "${out}" != *"checks passed"* ]]; echo $?)"
scene public-skipped yes "${SKIPPED}"
echo "[${PULL_SKIPPED},${PUSH_SKIPPED}]" > "${FAKE_GH}/head-runs"
out="$(TIMEOUT=2 land 7)"; code=$?
check "公開の repo は、 run が全部飛ばされて終わっていても merge しない (exit ${code}): ${out}" \
    "$([ "${code}" -eq 1 ] && [ "$(merged)" = 0 ] && [[ "${out}" == *"only skipped checks were reported on #7"* ]]; echo $?)"
# push の側の run だけが先に飛ばされて終わり、 PR の側の run は後から載る
scene private-push-first yes "${SKIPPED}" "${SKIPPED}" "${SKIPPED}" "${PASS}"
echo PRIVATE > "${FAKE_GH}/visibility"
printf '%s\n' "[${PUSH_SKIPPED}]" "[${PUSH_SKIPPED}]" "[$(run_of in_progress "" pull_request),${PUSH_SKIPPED}]" > "${FAKE_GH}/head-runs"
out="$(land 7)"; code=$?
check "private の repo でも、 PR の側の run が載るまでは待ち、 通ってから merge する (exit ${code}): ${out}" \
    "$([ "${code}" -eq 0 ] && [ "$(merged)" = 1 ] && [ "$(before_merge | grep -c '^pr checks')" = 4 ] && [[ "${out}" == *"checks passed"* ]] && [[ "${out}" != *"no check ran"* ]]; echo $?)"
# 1 回目の見では全部飛ばされていて、 直後に別の workflow の run が載る
scene private-late-workflow yes "${SKIPPED}" "${SKIPPED}" "${PASS}"
echo PRIVATE > "${FAKE_GH}/visibility"
printf '%s\n' "[${PULL_SKIPPED}]" "[$(run_of queued "" pull_request),${PULL_SKIPPED}]" > "${FAKE_GH}/head-runs"
out="$(land 7)"; code=$?
check "private の repo で、 全部飛ばされたと 1 回読んだ直後に別の run が載れば、 それを待つ (exit ${code}): ${out}" \
    "$([ "${code}" -eq 0 ] && [ "$(merged)" = 1 ] && [ "$(before_merge | grep -c '^pr checks')" = 3 ] && [[ "${out}" != *"no check ran"* ]]; echo $?)"
scene private-run-failed yes "${SKIPPED}"
echo PRIVATE > "${FAKE_GH}/visibility"; echo "[$(run_of completed startup_failure pull_request),${PUSH_SKIPPED}]" > "${FAKE_GH}/head-runs"
out="$(TIMEOUT=2 land 7)"; code=$?
check "private の repo で、 検査を載せずに落ちた run が在れば merge しない (exit ${code}): ${out}" "$([ "${code}" -eq 1 ] && [ "$(merged)" = 0 ]; echo $?)"
scene private-runs-unread yes "${SKIPPED}"
echo PRIVATE > "${FAKE_GH}/visibility"; echo unread > "${FAKE_GH}/head-runs"
out="$(TIMEOUT=2 land 7)"; code=$?
check "private の repo で run を読めない間は、 全部飛ばされたと読まない (exit ${code}): ${out}" "$([ "${code}" -eq 1 ] && [ "$(merged)" = 0 ]; echo $?)"
# push の側だけの workflow: PR の側の run は来ないので、 60 秒待ってから読む (= 見るたびに 1 秒と数える)
scene private-push-only yes "${SKIPPED}"
echo PRIVATE > "${FAKE_GH}/visibility"; echo "[${PUSH_SKIPPED}]" > "${FAKE_GH}/head-runs"
out="$(TIMEOUT=70 land 7)"; code=$?
check "private の repo で push の側の run しか来なければ、 60 秒ぶん待ってから merge する (exit ${code}): ${out}" \
    "$([ "${code}" -eq 0 ] && [ "$(merged)" = 1 ] && [ "$(before_merge | grep -c '^pr checks')" -ge 60 ] && [[ "${out}" == *"no check ran"* ]]; echo $?)"

finish
