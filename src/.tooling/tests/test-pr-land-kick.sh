#!/bin/bash
# test-pr-land-kick.sh - after a merge into a tool of the platform, pr-land.sh starts this machine's update once, and
# says why when it does not.
# shellcheck source=helpers/pr_land_fixture.sh
. "$(dirname "$0")/helpers/pr_land_fixture.sh"

# --- 器の道具へ merge したら、 その機械の取り込みを 1 回すぐ起こす ---
# 器の設定は temp の器の根の manifest/repos.toml (= 作り物の gh が答える repo は o/r なので、 道具は tools/r)

scene kick-tracked yes "${PASS}"
tool_entry main 'auto_update = true'
out="$(land 7)"; code=$?
check "追う branch への merge で取り込みを 1 回だけ起こし、 道具の名前を言う (exit ${code}): ${out}" \
    "$([ "${code}" -eq 0 ] && [ "$(KICKS)" = 1 ] && [[ "${out}" == *"pr-land: kicked the platform update for r"* ]]; echo $?)"

scene kick-mark yes "${PASS}"
tool_entry main 'auto_update = true'
rm -rf "${AGENT_PLATFORM_ROOT}/state/platform"
out="$(land 7)"; code=$?
check "印の folder が無くても作って、 起こす前に印を置く (exit ${code}, 起こした時の印の古さ: $(MARKS)): ${out}" \
    "$([ "${code}" -eq 0 ] && [ "$(KICKS)" = 1 ] && fresh "$(MARKS)"; echo $?)"
scene kick-mark-stale yes "${PASS}"
tool_entry main 'auto_update = true'
mkdir -p "${AGENT_PLATFORM_ROOT}/state/platform"; touch -t 200001010000 "${MARK}"
out="$(land 7)"
check "古い印は mtime を今にしてから起こす (起こした時の印の古さ: $(MARKS)): ${out}" "$([ "$(KICKS)" = 1 ] && fresh "$(MARKS)"; echo $?)"
scene kick-mark-fails yes "${PASS}"
tool_entry main 'auto_update = true'
mkdir -p "${AGENT_PLATFORM_ROOT}/state"; rm -rf "${AGENT_PLATFORM_ROOT}/state/platform"; touch "${AGENT_PLATFORM_ROOT}/state/platform"
out="$(land 7)"; code=$?
rm -f "${AGENT_PLATFORM_ROOT}/state/platform"
check "印を置けなくても起こしは打ち、 merge は進めて、 理由を 1 行言う (exit ${code}): ${out}" \
    "$([ "${code}" -eq 0 ] && [ "$(merged)" = 1 ] && [ "$(KICKS)" = 1 ] && [ "$(MARKS)" = "none " ] && [[ "${out}" == *"pr-land: rerun mark not placed: "* ]] \
        && [[ "${out}" == *"pr-land: kicked the platform update for r"* ]]; echo $?)"

scene kick-branch yes "${PASS}"
tool_entry develop 'auto_update = true'
rm -rf "${AGENT_PLATFORM_ROOT}/state/platform"
out="$(land 7)"; code=$?
check "道具が追わない branch への merge では起こさず、 理由を言う (exit ${code}): ${out}" \
    "$([ "${code}" -eq 0 ] && [ "$(merged)" = 1 ] && [ "$(KICKS)" = 0 ] && [[ "${out}" == *"platform update not kicked: r follows develop, not main"* ]]; echo $?)"
check "起こさない時は印も置かない" "$([ ! -e "${MARK}" ]; echo $?)"

scene kick-unknown yes "${PASS}"
tool_entry main 'auto_update = true'
rm -rf "${AGENT_PLATFORM_ROOT}/tools/r"
out="$(land 7)"; code=$?
check "器に clone の無い repo では起こさず、 理由を言う (exit ${code}): ${out}" \
    "$([ "${code}" -eq 0 ] && [ "$(merged)" = 1 ] && [ "$(KICKS)" = 0 ] && [[ "${out}" == *"platform update not kicked: r has no clone"* ]]; echo $?)"

scene kick-listed yes "${PASS}"
tool_entry main 'auto_update = true'
printf '[[repo]]\nname = "other"\nurl = "git@github.com:o/other.git"\npath = "tools/other"\nbranch = "main"\nauto_update = true\n' > "${AGENT_PLATFORM_ROOT}/manifest/repos.toml"
out="$(land 7)"; code=$?
check "clone は在っても器の設定に無い repo では起こさない (exit ${code}): ${out}" \
    "$([ "$(KICKS)" = 0 ] && [[ "${out}" == *"platform update not kicked: r is not a tool of the platform"* ]]; echo $?)"

for field in 'auto_update = false' 'auto_update = true
freeze = "held for a test"'; do
    scene kick-held yes "${PASS}"
    tool_entry main "${field}"
    out="$(land 7)"
    check "取り込まれない道具 (${field//$'\n'/, }) では起こさない: ${out}" "$([ "$(KICKS)" = 0 ] && [[ "${out}" == *"platform update not kicked: r is "* ]]; echo $?)"
done

scene kick-personal yes "${PASS}"
tool_entry develop 'auto_update = true'
printf '[[repo]]\nname = "r"\nbranch = "main"\n' > "${AGENT_PLATFORM_ROOT}/config/platform/repos.toml"
out="$(land 7)"
check "この機械の設定が重なった追う branch で決める: ${out}" "$([ "$(KICKS)" = 1 ] && [[ "${out}" == *"kicked the platform update for r"* ]]; echo $?)"

scene kick-broken yes "${PASS}"
tool_entry main 'auto_update = true'
printf 'this is = = not toml\n' > "${AGENT_PLATFORM_ROOT}/config/platform/repos.toml"
out="$(land 7)"; code=$?
check "設定を読めない時は起こさず、 merge は進める (exit ${code}): ${out}" \
    "$([ "${code}" -eq 0 ] && [ "$(merged)" = 1 ] && [ "$(KICKS)" = 0 ] && [[ "${out}" == *"platform update not kicked: the platform's repos.toml is unreadable"* ]]; echo $?)"

scene kick-fails yes "${PASS}"
tool_entry main 'auto_update = true'
touch "${FAKE_KICK_FAIL}"
out="$(land 7 --tag v9.0.0)"; code=$?
check "起こす命令が落ちても merge と tag は進み、 理由を 1 行言う (exit ${code}): ${out}" \
    "$([ "${code}" -eq 0 ] && [ "$(merged)" = 1 ] && [ "$(KICKS)" = 1 ] && [[ "${out}" == *"platform update not kicked: ${WORK}/fake-kick failed (Could not find service)"* ]] \
        && [[ "${out}" == *"v9.0.0 placed on ${MERGE:0:7} and pushed"* ]]; echo $?)"

scene kick-noplist yes "${PASS}"
tool_entry main 'auto_update = true'
mkdir -p "${WORK}/home"
out="$(HOME="${WORK}/home" env -u PR_LAND_KICK AGENT_TIER=tiers/P0 PR_LAND_GH="${WORK}/gh" PR_LAND_INTERVAL=0 PATH="${WORK}/nolaunchctl:${PATH}" bash "${LAND}" 7 2>&1)"; code=$?
check "既定の命令は plist の無い機械では起こさず、 理由を言う (exit ${code}): ${out}" \
    "$([ "${code}" -eq 0 ] && [ "$(merged)" = 1 ] && [[ "${out}" == *"platform update not kicked: ${WORK}/home/Library/LaunchAgents/com.synforger.platform-update.plist does not exist"* ]]; echo $?)"

# 道具は器の一覧の行の url の末尾の repo の名前で引き、 clone は行の path で見る (= 器の repo のように tools/ の外でもよい)
for url in git@github.com:o/r.git https://github.com/o/r.git https://github.com/o/r "${WORK}/mirrors/r"; do
    scene kick-url yes "${PASS}"
    platform_entry manifest "${url}" manifest main 'auto_update = true'
    out="$(land 7)"; code=$?
    check "url の末尾が repo の名前なら、 path が tools の外の道具も起こす (${url}) (exit ${code}): ${out}" \
        "$([ "${code}" -eq 0 ] && [ "$(KICKS)" = 1 ] && [[ "${out}" == *"pr-land: kicked the platform update for manifest"* ]]; echo $?)"
done
for url in git@github.com:o/r2.git git@github.com:o/xr.git https://github.com/o/r/other.git; do
    scene kick-nourl yes "${PASS}"
    tool_entry main 'auto_update = true'
    sed -i.bak "s|git@github.com:o/r.git|${url}|" "${AGENT_PLATFORM_ROOT}/manifest/repos.toml"
    out="$(land 7)"
    check "url の末尾が repo の名前と合わない道具は引かず、 path が合っても起こさない (${url}): ${out}" \
        "$([ "$(KICKS)" = 0 ] && [[ "${out}" == *"platform update not kicked: r is not a tool of the platform"* ]]; echo $?)"
done
scene kick-noclone yes "${PASS}"
platform_entry manifest git@github.com:o/r.git manifest main 'auto_update = true'
sed -i.bak 's|path = "manifest"|path = "emptied"|' "${AGENT_PLATFORM_ROOT}/manifest/repos.toml"
out="$(land 7)"
check "行の path に clone が無ければ起こさず、 その path を言う: ${out}" \
    "$([ "$(KICKS)" = 0 ] && [[ "${out}" == *"platform update not kicked: manifest has no clone at ${AGENT_PLATFORM_ROOT}/emptied"* ]]; echo $?)"

finish
