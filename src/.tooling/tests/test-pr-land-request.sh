#!/bin/bash
# test-pr-land-request.sh - the merge request of pr-land.sh: what it passes on (head, author, subject, body), what it
# says when GitHub refuses, and how it asks again when a read drops.
# shellcheck source=helpers/pr_land_fixture.sh
. "$(dirname "$0")/helpers/pr_land_fixture.sh"

# --- --author-email: merge の頼みにそのまま渡し、 値が無ければ usage で止まる ---
scene author yes "${PASS}"
out="$(land 7 --author-email 1+a@users.noreply.github.com)"; code=$?
check "--author-email を gh pr merge へ渡す (exit ${code}): ${out}" "$([ "${code}" -eq 0 ] && grep -qxF "pr merge 7 --squash --match-head-commit ${OLD} --author-email 1+a@users.noreply.github.com" "${FAKE_GH}/calls"; echo $?)"
check "先頭に検査が載っていれば、 workflow を読まずに待って merge する" "$(! grep -q '^api repos/{owner}/{repo}/contents/' "${FAKE_GH}/calls"; echo $?)"
out="$(land 7 --author-email)"; code=$?
check "--author-email に値が無ければ usage で止まる (exit ${code})" "$([ "${code}" -eq 2 ]; echo $?)"

# --- 検査は通ったが merge が通らなかった (= 衝突): tag を打たない ---
scene conflict no "${PASS}"
out="$(land 7 --merge --tag v1.0.0)"; code=$?
check "merge されなかったら止まる (exit ${code}): ${out}" "$([ "${code}" -eq 1 ] && [[ "${out}" == *"#7 is OPEN after the merge was asked for"* ]]; echo $?)"
check "merge されなかったら tag を打たない (= 手元にも origin にも無い)" "$([ -z "$(git tag -l v1.0.0)" ] && [ -z "$(git ls-remote --tags origin v1.0.0)" ]; echo $?)"
check "頼んだ merge の仕方で打っている" "$(grep -q '^api -X PUT repos/{owner}/{repo}/pulls/7/merge -f merge_method=merge ' "${FAKE_GH}/calls"; echo $?)"

check "gh が何も言わずに通らなかった時は、 衝突か branch の決まりと言う" "$([[ "${out}" == *"(a conflict, or a rule of the branch)"* ]]; echo $?)"

# --- merge が通らず GitHub が理由を言った: その 1 行を添えて止まり、 頼み直さない ---
scene refused yes "${PASS}"
printf '%s\n' "direnv: loading ~/x/.envrc" "gh: Head branch was modified. Review and try the merge again. (HTTP 409)" > "${FAKE_GH}/rest.err"
out="$(land 7 --tag v2.0.0)"; code=$?
check "GitHub の言った理由を添えて止まる (exit ${code}): ${out}" "$([ "${code}" -eq 1 ] && [[ "${out}" == *"#7 is OPEN after the merge was asked for (gh: Head branch was modified. Review and try the merge again. (HTTP 409))"* ]] && [[ "${out}" != *"direnv"* ]]; echo $?)"
check "断られたら頼み直さず、 tag も打たない" "$([ "$(merged)" = 1 ] && [ -z "$(git tag -l v2.0.0)" ]; echo $?)"
scene refused-author yes "${PASS}"
echo "X Pull request #7 is not mergeable: the base branch policy prohibits the merge." > "${FAKE_GH}/merge.err"
out="$(land 7 --author-email 1+a@users.noreply.github.com)"; code=$?
check "author を決めた merge が断られても、 author の無い口へは回らない (exit ${code}): ${out}" "$([ "${code}" -eq 1 ] && [ "$(merged)" = 1 ] && [[ "${out}" == *"(gh: X Pull request #7 is not mergeable: the base branch policy prohibits the merge.)"* ]]; echo $?)"

# --- 1 回の答えで先を決める読みが網の切れで落ちた: 訊き直し、 読めなければ gh の言った理由で止まる ---
scene drops-once yes "${PASS}"
printf '%s\n' "repo view" "repo view" "pr view" "api repos/{owner}/{repo}/actions/workflows" > "${FAKE_GH}/drops"
out="$(land 7)"; code=$?
check "待つ前の読みが 1〜2 回落ちても、 訊き直して merge する (exit ${code}): ${out}" \
    "$([ "${code}" -eq 0 ] && [ "$(merged)" = 1 ] && [ ! -s "${FAKE_GH}/drops" ]; echo $?)"
scene drops-repo yes "${PASS}"
printf '%s\n' "repo view" "repo view" "repo view" > "${FAKE_GH}/drops"
out="$(land 7)"; code=$?
check "repo を読めないままなら、 口座のせいにせず gh の言った理由で止まる (exit ${code}): ${out}" \
    "$([ "${code}" -eq 1 ] && [ "$(merged)" = 0 ] && [[ "${out}" == *"operation timed out"* ]] && [[ "${out}" != *"may not see"* ]]; echo $?)"
scene drops-pr yes "${PASS}"
printf '%s\n' "pr view" "pr view" "pr view" > "${FAKE_GH}/drops"
out="$(land 7)"; code=$?
check "PR を読めないままなら、 その番号が無いとは言わずに止まる (exit ${code}): ${out}" \
    "$([ "${code}" -eq 1 ] && [ "$(merged)" = 0 ] && [[ "${out}" == *"operation timed out"* ]] && [[ "${out}" != *"has no #7"* ]]; echo $?)"

# --- the subject and the body reach both ways of merging ---
printf '%s\n' "the body" > "${WORK}/body.md"
scene text yes "${PASS}"
land 7 --subject "fix: a title" --body-file "${WORK}/body.md" >/dev/null
check "the merge gets the subject, the body file and the head" "$(grep -qxF "api -X PUT repos/{owner}/{repo}/pulls/7/merge -f merge_method=squash -f sha=${OLD} -f commit_title=fix: a title -F commit_message=@${WORK}/body.md" "${FAKE_GH}/calls"; echo $?)"
scene text-author yes "${PASS}"
land 7 --subject "fix: a title" --body-file "${WORK}/body.md" --author-email 1+a@users.noreply.github.com >/dev/null
check "gh pr merge gets the same text" "$(grep -qxF "pr merge 7 --squash --match-head-commit ${OLD} --author-email 1+a@users.noreply.github.com --subject fix: a title --body-file ${WORK}/body.md" "${FAKE_GH}/calls"; echo $?)"

finish
