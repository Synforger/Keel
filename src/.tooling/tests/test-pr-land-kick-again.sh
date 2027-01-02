#!/bin/bash
# test-pr-land-kick-again.sh - pr-land.sh starts the update a second time only when the merge commit's tree differs from
# the PR head's, after the runs on the merge commit are done.
# shellcheck source=helpers/pr_land_fixture.sh
. "$(dirname "$0")/helpers/pr_land_fixture.sh"

# merge の commit の木が PR の先頭の木と違う時だけ、 その commit の検査が済んでからもう 1 回起こす

again_scene() {   # again_scene <名前> <merge の commit の run の行...>
    scene "$1" yes "${PASS}"; shift
    tool_entry main 'auto_update = true'
    trees treeA treeB
    [ $# -eq 0 ] || printf '%s\n' "$@" > "${FAKE_GH}/merge-runs"
}
reads() { grep -c "^run list --commit ${MERGE}" "${FAKE_GH}/calls"; }

scene kick-same yes "${PASS}"
tool_entry main 'auto_update = true'
trees treeA treeA
out="$(land 7)"; code=$?
check "木が同じなら 1 回だけ起こし、 merge の commit の run を待たない (exit ${code}): ${out}" \
    "$([ "${code}" -eq 0 ] && [ "$(KICKS)" = 1 ] && [ "$(reads)" = 0 ] && [[ "${out}" != *"again"* ]]; echo $?)"

again_scene kick-again pending pending pass
out="$(land 7)"; code=$?
check "木が違えば、 run が全部済むまで待ってからもう 1 回起こす (exit ${code}): ${out}" \
    "$([ "${code}" -eq 0 ] && [ "$(merged)" = 1 ] && [ "$(KICKS)" = 2 ] && [ "$(reads)" = 3 ] \
        && [ "$(sed -n 1p "${FAKE_KICK_LOG}")" = "after 0 reads of the merge runs" ] && [ "$(sed -n 2p "${FAKE_KICK_LOG}")" = "after 3 reads of the merge runs" ] \
        && [[ "${out}" == *"pr-land: kicked the platform update again after the checks of ${MERGE:0:7}"* ]]; echo $?)"

again_scene kick-again-mark pending pass
out="$(land 7)"
check "2 回目の起こしの前にも印を置き直す (= 1 回目の後に印が古くなっていても、 起こした時の印の古さは両方とも新しい: $(MARKS)): ${out}" \
    "$([ "$(KICKS)" = 2 ] && fresh "$(sed -n 1p "${FAKE_MARK_LOG}")" && fresh "$(sed -n 2p "${FAKE_MARK_LOG}")"; echo $?)"

again_scene kick-again-long pending pending pass
printf '%s\n' 0 5 100 190 > "${FAKE_GH}/clock"
out="$(land 7)"; code=$?
check "2 回目の起こしの前に merge の commit の run を 60 秒より長く待ったら、 待った秒を 1 行言う (exit ${code}): ${out}" \
    "$([ "${code}" -eq 0 ] && [ "$(KICKS)" = 2 ] && [[ "${out}" == *"pr-land: waited 90s for the runs on ${MERGE:0:7}"$'\n'"pr-land: kicked the platform update again after the checks of ${MERGE:0:7}"* ]]; echo $?)"
again_scene kick-again-edge pending pass
printf '%s\n' 0 5 100 160 > "${FAKE_GH}/clock"
out="$(land 7)"
check "2 回目の起こしの前の待ちがちょうど 60 秒なら、 待った秒を言わない: ${out}" "$([[ "${out}" != *"waited "* ]] && [[ "${out}" == *"kicked the platform update again"* ]]; echo $?)"
again_scene kick-again-long-red pending fail
printf '%s\n' 0 5 100 400 > "${FAKE_GH}/clock"
out="$(land 7)"
check "run が赤で終わった長い待ちも、 待った秒を言ってから理由を言う: ${out}" \
    "$([[ "${out}" == *"pr-land: waited 300s for the runs on ${MERGE:0:7}"$'\n'"pr-land: ${NOT_AGAIN} a run on ${MERGE:0:7} did not pass"* ]]; echo $?)"
scene kick-same-long yes "${PASS}"
tool_entry main 'auto_update = true'
trees treeA treeA
printf '%s\n' 0 5 100 900 > "${FAKE_GH}/clock"
out="$(land 7)"
check "木が同じで待たなければ、 待った秒の行は出ない: ${out}" "$([[ "${out}" != *"waited "* ]]; echo $?)"

again_scene kick-again-tag pass
out="$(land 7 --tag v10.0.0)"; code=$?
check "run が最初から緑ならすぐ 2 回目を起こし、 tag も打つ (exit ${code}): ${out}" \
    "$([ "${code}" -eq 0 ] && [ "$(KICKS)" = 2 ] && [ "$(reads)" = 1 ] && [[ "${out}" == *"v10.0.0 placed on ${MERGE:0:7} and pushed"* ]]; echo $?)"

again_scene kick-red pending fail
out="$(land 7)"; code=$?
check "run が赤なら 2 回目を起こさず、 理由を 1 行言い、 merge は進める (exit ${code}): ${out}" \
    "$([ "${code}" -eq 0 ] && [ "$(merged)" = 1 ] && [ "$(KICKS)" = 1 ] && [[ "${out}" == *"${NOT_AGAIN} a run on ${MERGE:0:7} did not pass"* ]]; echo $?)"

again_scene kick-cancelled pending cancelled
out="$(land 7)"; code=$?
check "run が打ち切られただけなら「通らなかった」 と言わず、 2 回目は起こさない (exit ${code}): ${out}" \
    "$([ "${code}" -eq 0 ] && [ "$(KICKS)" = 1 ] && [[ "${out}" == *"${NOT_AGAIN} the runs on ${MERGE:0:7} were cancelled"* ]] && [[ "${out}" != *"did not pass"* ]]; echo $?)"

again_scene kick-unread unread pending pass
out="$(land 7)"; code=$?
check "merge の後の run の読みが落ちたら訊き直し、 済んでから 2 回目を起こす (exit ${code}): ${out}" \
    "$([ "${code}" -eq 0 ] && [ "$(KICKS)" = 2 ] && [ "$(reads)" = 3 ]; echo $?)"
again_scene kick-unreadable unread
out="$(TIMEOUT=2 land 7)"; code=$?
check "merge の後の run をずっと読めなければ「run が来ない」 と言わない (exit ${code}): ${out}" \
    "$([ "${code}" -eq 0 ] && [ "$(KICKS)" = 1 ] && [[ "${out}" == *"${NOT_AGAIN} gh could not read the runs on ${MERGE:0:7}"* ]] && [[ "${out}" != *"no run was reported"* ]]; echo $?)"

again_scene kick-slow pending
out="$(TIMEOUT=3 land 7)"; code=$?
check "run が上限までに済まなければ 2 回目を起こさず、 理由を 1 行言い、 merge は進める (exit ${code}): ${out}" \
    "$([ "${code}" -eq 0 ] && [ "$(merged)" = 1 ] && [ "$(KICKS)" = 1 ] && [[ "${out}" == *"${NOT_AGAIN} the runs on ${MERGE:0:7} did not finish in 3s"* ]]; echo $?)"

again_scene kick-norun
out="$(TIMEOUT=3 land 7)"; code=$?
check "run が 1 本も来なければ上限を待たずに切り、 2 回目を起こさず理由を言う (exit ${code}): ${out}" \
    "$([ "${code}" -eq 0 ] && [ "$(KICKS)" = 1 ] && [[ "${out}" == *"${NOT_AGAIN} no run was reported on ${MERGE:0:7}"* ]]; echo $?)"

again_scene kick-again-fails pass
echo 1 > "${FAKE_KICK_FAIL}"
out="$(land 7)"; code=$?
check "2 回目の起こしだけが落ちたら、 理由を 1 行言い、 merge は進める (exit ${code}): ${out}" \
    "$([ "${code}" -eq 0 ] && [ "$(merged)" = 1 ] && [ "$(KICKS)" = 2 ] && [[ "${out}" == *"pr-land: kicked the platform update for r"* ]] \
        && [[ "${out}" == *"${NOT_AGAIN} ${WORK}/fake-kick failed (Could not find service)"* ]]; echo $?)"

scene kick-no-trees yes "${PASS}"
tool_entry main 'auto_update = true'
out="$(land 7)"; code=$?
check "木を読めない時は 2 回目を起こさず、 理由を言う (exit ${code}): ${out}" \
    "$([ "${code}" -eq 0 ] && [ "$(merged)" = 1 ] && [ "$(KICKS)" = 1 ] && [ "$(reads)" = 0 ] && [[ "${out}" == *"${NOT_AGAIN} could not read the trees of ${MERGE:0:7}"* ]]; echo $?)"

scene kick-untracked-again yes "${PASS}"
tool_entry develop 'auto_update = true'
trees treeA treeB
printf '%s\n' pass > "${FAKE_GH}/merge-runs"
out="$(land 7)"
check "最初の起こしをしなかった時は、 木が違っても run を待たず 2 回目も起こさない: ${out}" \
    "$([ "$(KICKS)" = 0 ] && [ "$(reads)" = 0 ] && [[ "${out}" != *"again"* ]]; echo $?)"

finish
