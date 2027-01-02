#!/bin/bash
# test-pr-land-peer.sh - pr-land.sh starts the update of the other machines too, by the peer names of the client's
# configuration, at the same times as this machine's.
# shellcheck source=helpers/pr_land_fixture.sh
. "$(dirname "$0")/helpers/pr_land_fixture.sh"

# --- もう 1 台の機械の取り込みも、 同じ時に起こす (= 相手の名前は器の client の設定の `agent_message_peers` から読む) ---
PEER_CONFIG="${AGENT_PLATFORM_ROOT}/config/claude-pwa-client/config.json"
PEERS_LOG() { [ -f "${FAKE_PEER_LOG}" ] && tr '\n' ' ' < "${FAKE_PEER_LOG}" || true; }
peer_scene() {   # peer_scene <名前> <peers の JSON>  (= 追う道具の場面に、 この peers の設定を置く)
    scene "$1" yes "${PASS}"
    tool_entry main 'auto_update = true'
    rm -f "${FAKE_PEER_LOG}" "${FAKE_PEER_FAIL}"
    mkdir -p "$(dirname "${PEER_CONFIG}")"
    printf '{"machine_name": "company", "agent_message_peers": %s}\n' "$2" > "${PEER_CONFIG}"
}

peer_scene peer-one '{"home": {"url": "https://h.example", "address": "100.64.0.2"}}'
out="$(land 7)"; code=$?
check "設定の相手の名前で 1 回起こし、 この機械も 1 回起こす (exit ${code}): ${out}" \
    "$([ "${code}" -eq 0 ] && [ "$(KICKS)" = 1 ] && [ "$(PEERS_LOG)" = "home " ] \
        && [[ "${out}" == *"pr-land: kicked the platform update for r"$'\n'"pr-land: kicked the platform update on home"* ]]; echo $?)"

# 起こしは、 merge を確かめた直後に打つ (= 元の branch の削除と merge の記録より前)。 この機械と相手を起こす命令が呼ばれた時の、
# origin の branch の有無と、 merge の記録のために PR を読んだ回数を、 呼ばれた順に order.log へ足す作り物で見る
cat > "${WORK}/fake-order" <<'ORDER'
#!/bin/bash
echo "$1 branch=$([ -n "$(git ls-remote --heads origin topic)" ] && echo present || echo gone) record-reads=$(grep -c mergedAt "${FAKE_GH}/calls")" >> "${FAKE_ORDER_LOG}"
ORDER
printf '#!/bin/bash\nexec "%s/fake-order" local\n' "${WORK}" > "${WORK}/fake-kick-order"
printf '#!/bin/bash\nexec "%s/fake-order" "peer-$1"\n' "${WORK}" > "${WORK}/fake-peer-order"
chmod +x "${WORK}/fake-order" "${WORK}/fake-kick-order" "${WORK}/fake-peer-order"
export FAKE_ORDER_LOG="${WORK}/order.log"
peer_scene kick-first '{"home": {}}'
rm -f "${FAKE_ORDER_LOG}"
out="$(AGENT_TIER=tiers/P0 PR_LAND_KICK="${WORK}/fake-kick-order" PR_LAND_PEER_KICK="${WORK}/fake-peer-order" PR_LAND_GH="${WORK}/gh" PR_LAND_INTERVAL=0 bash "${LAND}" 7 2>&1)"; code=$?
check "起こしは元の branch の削除と merge の記録より前に打たれ、 その後で削除と記録が行われる (exit ${code}, 呼ばれた順: $(tr '\n' ',' < "${FAKE_ORDER_LOG}")): ${out}" \
    "$([ "${code}" -eq 0 ] && [ "$(cat "${FAKE_ORDER_LOG}")" = "$(printf 'local branch=present record-reads=0\npeer-home branch=present record-reads=0')" ] \
        && [ -z "$(git ls-remote --heads origin topic)" ] && [ "$(grep -c mergedAt "${FAKE_GH}/calls")" = 1 ]; echo $?)"

peer_scene peer-two '{"home": {}, "office": {}}'
out="$(land 7)"
check "相手が 2 台なら 1 台ずつ名前で起こす: ${out}" \
    "$([ "$(PEERS_LOG)" = "home office " ] && [[ "${out}" == *"kicked the platform update on home"* ]] && [[ "${out}" == *"kicked the platform update on office"* ]]; echo $?)"

peer_scene peer-fails '{"home": {}, "office": {}}'
echo "home 0" > "${FAKE_PEER_FAIL}"
out="$(land 7 --tag v11.0.0)"; code=$?
check "相手の命令が落ちたら理由を 1 行言い、 後の相手・merge・tag は進める (exit ${code}): ${out}" \
    "$([ "${code}" -eq 0 ] && [ "$(merged)" = 1 ] && [ "$(PEERS_LOG)" = "home office " ] \
        && [[ "${out}" == *"pr-land: peer update not kicked: home: peer refused"* ]] && [[ "${out}" == *"kicked the platform update on office"* ]] \
        && [[ "${out}" == *"v11.0.0 placed on ${MERGE:0:7} and pushed"* ]]; echo $?)"

peer_scene peer-local-fails '{"home": {}}'
touch "${FAKE_KICK_FAIL}"
out="$(land 7)"; code=$?
check "この機械の起こしが落ちても、 相手へは起こす (exit ${code}): ${out}" \
    "$([ "${code}" -eq 0 ] && [ "$(PEERS_LOG)" = "home " ] && [[ "${out}" == *"platform update not kicked: ${WORK}/fake-kick failed"* ]] \
        && [[ "${out}" == *"kicked the platform update on home"* ]]; echo $?)"

peer_scene peer-none '{}'
out="$(land 7)"; code=$?
check "相手が 1 台も書かれていなければ起こさず、 理由を言い、 この機械は起こす (exit ${code}): ${out}" \
    "$([ "${code}" -eq 0 ] && [ "$(KICKS)" = 1 ] && [ -z "$(PEERS_LOG)" ] && [[ "${out}" == *"pr-land: peer update not kicked: no peer is configured in ${PEER_CONFIG}"* ]]; echo $?)"

peer_scene peer-broken '{}'
printf 'not json\n' > "${PEER_CONFIG}"
out="$(land 7)"; code=$?
check "client の設定を読めなければ起こさず、 理由を言い、 merge は進める (exit ${code}): ${out}" \
    "$([ "${code}" -eq 0 ] && [ "$(merged)" = 1 ] && [ -z "$(PEERS_LOG)" ] && [[ "${out}" == *"pr-land: peer update not kicked: ${PEER_CONFIG} is unreadable"* ]]; echo $?)"

peer_scene peer-noconfig '{}'
rm -f "${PEER_CONFIG}"
out="$(land 7)"
check "client の設定が無い機械では起こさず、 理由を言う: ${out}" \
    "$([ -z "$(PEERS_LOG)" ] && [[ "${out}" == *"pr-land: peer update not kicked: ${PEER_CONFIG} does not exist on this machine"* ]]; echo $?)"

peer_scene peer-untracked '{"home": {}}'
tool_entry develop 'auto_update = true'
out="$(land 7)"
check "器の道具でない merge (追わない branch) では、 相手へも起こさず、 相手の行も言わない: ${out}" \
    "$([ -z "$(PEERS_LOG)" ] && [[ "${out}" != *"peer update"* ]] && [[ "${out}" != *" on home"* ]]; echo $?)"

peer_scene peer-again '{"home": {}}'
trees treeA treeB
printf '%s\n' pending pass > "${FAKE_GH}/merge-runs"
out="$(land 7)"; code=$?
check "木が違えば、 run が済んだ後に相手へももう 1 回起こす (exit ${code}): ${out}" \
    "$([ "${code}" -eq 0 ] && [ "$(KICKS)" = 2 ] && [ "$(PEERS_LOG)" = "home home " ] \
        && [[ "${out}" == *"pr-land: kicked the platform update on home again after the checks of ${MERGE:0:7}"* ]]; echo $?)"

peer_scene peer-again-red '{"home": {}}'
trees treeA treeB
printf '%s\n' pending fail > "${FAKE_GH}/merge-runs"
out="$(land 7)"
check "run が赤なら相手へも起こし直さない: ${out}" \
    "$([ "$(PEERS_LOG)" = "home " ] && [[ "${out}" == *"${NOT_AGAIN} a run on ${MERGE:0:7} did not pass"* ]] && [[ "${out}" != *"on home again"* ]]; echo $?)"

peer_scene peer-again-fails '{"home": {}}'
trees treeA treeB
printf '%s\n' pass > "${FAKE_GH}/merge-runs"
echo "home 1" > "${FAKE_PEER_FAIL}"
out="$(land 7)"; code=$?
check "相手への 2 回目だけが落ちたら、 理由を 1 行言い、 merge は進める (exit ${code}): ${out}" \
    "$([ "${code}" -eq 0 ] && [ "$(merged)" = 1 ] && [ "$(PEERS_LOG)" = "home home " ] \
        && [[ "${out}" == *"pr-land: kicked the platform update on home"$'\n'* ]] && [[ "${out}" == *"pr-land: peer update not kicked again: home: peer refused"* ]]; echo $?)"

peer_scene peer-first-failed-no-again '{"home": {}}'
trees treeA treeB
printf '%s\n' pass > "${FAKE_GH}/merge-runs"
echo "home 0" > "${FAKE_PEER_FAIL}"
out="$(land 7)"
check "最初に起こせなかった相手へは、 2 回目も起こさない: ${out}" "$([ "$(PEERS_LOG)" = "home " ]; echo $?)"

# 既定の命令は `tabs peer-update <名前>` (= PATH の先頭に作り物の tabs を置く。 PR_LAND_PEER_KICK は渡さない)
peer_scene peer-default '{"home": {}}'
mkdir -p "${WORK}/fake-bin"
printf '#!/bin/bash\necho "$*" >> "${FAKE_PEER_LOG}"\n' > "${WORK}/fake-bin/tabs"; chmod +x "${WORK}/fake-bin/tabs"
out="$(AGENT_TIER=tiers/P0 PR_LAND_KICK="${WORK}/fake-kick" PR_LAND_GH="${WORK}/gh" PR_LAND_INTERVAL=0 PATH="${WORK}/fake-bin:${PATH}" bash "${LAND}" 7 2>&1)"
check "既定の命令は tabs peer-update に相手の名前を付けて呼ぶ: ${out}" \
    "$([ "$(PEERS_LOG)" = "peer-update home " ] && [[ "${out}" == *"kicked the platform update on home"* ]]; echo $?)"

peer_scene peer-no-tabs '{"home": {}}'
# PATH は、 この機械の命令から tabs だけを抜いた folder 1 つ (= python3 の folder には client の tabs が、 /usr/bin には macOS の端末の tabs が
# 在りうるので、 folder を並べると本物を呼ぶ)
mkdir -p "${WORK}/no-tabs-bin"
ln -s "$(command -v python3)" "$(command -v bash)" "${WORK}/no-tabs-bin"
ln -s /usr/bin/* /bin/* "${WORK}/no-tabs-bin" 2>/dev/null   # 同じ名前は先の物を残す
rm -f "${WORK}/no-tabs-bin/tabs"
out="$(AGENT_TIER=tiers/P0 PR_LAND_KICK="${WORK}/fake-kick" PR_LAND_GH="${WORK}/gh" PR_LAND_INTERVAL=0 LC_ALL=C PATH="${WORK}/no-tabs-bin" bash "${LAND}" 7 2>&1)"; code=$?
check "tabs が無い機械では相手へ起こせず、 理由を言い、 merge は進める (exit ${code}): ${out}" \
    "$([ "${code}" -eq 0 ] && [ "$(merged)" = 1 ] && [[ "${out}" == *"pr-land: peer update not kicked: home: "*"tabs: command not found"* ]]; echo $?)"
rm -f "${PEER_CONFIG}" "${FAKE_PEER_LOG}" "${FAKE_PEER_FAIL}"

finish
