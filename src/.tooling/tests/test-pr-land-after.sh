#!/bin/bash
# test-pr-land-after.sh - what pr-land.sh does after a merge: the tag on the merge commit, the merged branch on origin,
# and a git call that origin never answers.
# shellcheck source=helpers/pr_land_fixture.sh
. "$(dirname "$0")/helpers/pr_land_fixture.sh"

# --- 着地して tag: merge の commit に付く (= 手元の古い main ではない) ---
scene tagged yes "${PASS}"
out="$(land 7 --tag v1.0.0)"; code=$?
check "着地したら tag を打って push する (exit ${code}): ${out}" "$([ "${code}" -eq 0 ] && [[ "${out}" == *"v1.0.0 placed on ${MERGE:0:7} and pushed"* ]]; echo $?)"
check "tag は merge の commit に付く (= 古い main ではない)" "$([ "$(git rev-parse v1.0.0)" = "${MERGE}" ] && [ "$(git rev-parse v1.0.0)" != "${OLD}" ]; echo $?)"
check "tag は origin にも在る" "$([ "$(git ls-remote --tags origin v1.0.0 | cut -f1)" = "${MERGE}" ]; echo $?)"

check "着地したら、 origin に残っていた元の branch を消す" "$([ -z "$(git ls-remote --heads origin topic)" ] && [[ "${out}" == *"removed the merged branch topic"* ]]; echo $?)"

# --- 元の branch: 残す指定 / PR の後に動いていたら触らない / merge されなかったら触らない ---
scene keep yes "${PASS}"
land 7 --keep-branch >/dev/null
check "--keep-branch では origin の branch も残す" "$([ -n "$(git ls-remote --heads origin topic)" ]; echo $?)"
HEAD_AT="${MERGE}" scene moved yes "${PASS}"
out="$(land 7)"; code=$?
check "PR の後に動いた branch は消さない (exit ${code}): ${out}" "$([ "${code}" -eq 0 ] && [ -n "$(git ls-remote --heads origin topic)" ] && [[ "${out}" == *"has moved since the PR (left alone)"* ]]; echo $?)"
scene unmerged no "${PASS}"
land 7 >/dev/null
check "merge されなかった PR の branch は消さない" "$([ -n "$(git ls-remote --heads origin topic)" ]; echo $?)"

# --- origin が答えない git の通信: 決めた秒で諦めて 1 行言う (= merge の後の片付けは 0 で終わり、 tag の手は止まる) ---
# 作り物の git は、 名指された副命令 (= HANG_GIT) だけ答えずに待ち、 ほかは本物へ渡す。 待つ長さは、 上限が効かない時に試験が必ず終わる秒
mkdir -p "${WORK}/slow-git"
cat > "${WORK}/slow-git/git" <<'GIT'
#!/bin/bash
[[ " $* " == *" ${HANG_GIT} "* ]] && { sleep 8; exit 1; }
exec "${REAL_GIT}" "$@"
GIT
chmod +x "${WORK}/slow-git/git"
REAL_GIT="$(command -v git)"; export REAL_GIT
hanging() { local what="$1"; shift; HANG_GIT="${what}" PR_LAND_GIT_TIMEOUT=1 PATH="${WORK}/slow-git:${PATH}" land "$@"; }
scene hang-ls-remote yes "${PASS}"
out="$(hanging ls-remote 7)"; code=$?
check "branch の問いに origin が答えなければ、 諦めて 1 行言い、 0 で終わる (exit ${code}): ${out}" \
    "$([ "${code}" -eq 0 ] && [ "$(merged)" = 1 ] && [[ "${out}" == *"could not ask origin for the merged branch topic (no answer in 1s); it may still be there"* ]] \
        && grep -q mergedAt "${FAKE_GH}/calls"; echo $?)"
scene hang-delete yes "${PASS}"
out="$(hanging --delete 7)"; code=$?
check "branch を消す頼みに origin が答えなければ、 諦めて 1 行言い、 0 で終わる (exit ${code}): ${out}" \
    "$([ "${code}" -eq 0 ] && [[ "${out}" == *"could not remove the merged branch topic from origin (no answer in 1s)"* ]] && [[ "${out}" != *"removed the merged branch"* ]]; echo $?)"
scene hang-fetch yes "${PASS}"
out="$(hanging fetch 7 --tag v5.0.0)"; code=$?
check "tag の前の取り込みに origin が答えなければ、 tag を打たずに止まる (exit ${code}): ${out}" \
    "$([ "${code}" -eq 1 ] && [[ "${out}" == *"could not fetch main (no answer in 1s); v5.0.0 was not placed"* ]] && [ -z "$(git tag -l v5.0.0)" ]; echo $?)"
scene hang-tag-push yes "${PASS}"
out="$(hanging "push -q origin v5.0.1" 7 --keep-branch --tag v5.0.1)"; code=$?
check "tag の push に origin が答えなければ、 手元にだけ在ると言って止まる (exit ${code}): ${out}" \
    "$([ "${code}" -eq 1 ] && [[ "${out}" == *"v5.0.1 is placed here but was not pushed (no answer in 1s)"* ]]; echo $?)"

finish
