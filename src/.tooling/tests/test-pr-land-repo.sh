#!/bin/bash
# test-pr-land-repo.sh - pr-land.sh by repository: public or private, with or without a workflow that runs on the PR,
# another repository named by --repo or URL, and the reader of `on:` (lib/pr_workflows.py).
# shellcheck source=helpers/pr_land_fixture.sh
. "$(dirname "$0")/helpers/pr_land_fixture.sh"
READER="${TOOLING}/lib/pr_workflows.py"

# --- workflow の無い private の repo: 待たずに merge する (= merge の前に手元で流す `task ci` が検査) ---
scene private-none yes '[]'
echo PRIVATE > "${FAKE_GH}/visibility"; echo 0 > "${FAKE_GH}/workflows"
out="$(TIMEOUT=2 land 7)"; code=$?
check "workflow の無い private の repo は待たずに merge する (exit ${code}): ${out}" "$([ "${code}" -eq 0 ] && [ "$(merged)" = 1 ] && [ "$(grep -c '^pr checks' "${FAKE_GH}/calls")" = 0 ] && [[ "${out}" == *"private repo with no workflow"* ]] && [[ "${out}" == *"its check is the task ci run before the merge"* ]]; echo $?)"
check "検査を待たない merge の記録には緑を読んだ時刻を書かない" "$(tail -n 1 "${RECORDS}/pr-land.jsonl" | python3 -c 'import json, sys; sys.exit("passed_at" in json.load(sys.stdin))'; echo $?)"
sleep 1
check "private の repo でも merge の記録は書き、 全部の試験は起こさない (記録は ${RECORDS}): ${out}" "$([[ "${out}" != *"full test run"* ]] && [ ! -f "${FAKE_TASK_LOG}" ] && [ ! -e "${RECORDS}/merge-runs.jsonl" ] && [ "$(tail -n 1 "${RECORDS}/pr-land.jsonl" | python3 -c 'import json, sys; print(json.load(sys.stdin)["merge_commit"])')" = "${MERGE}" ]; echo $?)"
mv "${RECORDS}" "${WORK}/records.kept"; : > "${WORK}/platform/state/ci-runs"
scene unrecorded yes "${PASS}"
out="$(land 7)"; code=$?
check "記録を書けなくても merge は止めず、 理由を 1 行言う (exit ${code}): ${out}" "$([ "${code}" -eq 0 ] && [ "$(merged)" = 1 ] && [[ "${out}" == *"the merge of #7 was not recorded"* ]]; echo $?)"
rm -f "${WORK}/platform/state/ci-runs"; mv "${WORK}/records.kept" "${RECORDS}"

# --- 別の repo の PR: --repo か PR の URL で名指せば、 今いる folder が何の repo でも、 gh の操作は全部その repo へ向く ---
scene named yes "${PASS}"
out="$(land 7 --repo acme/guard)"; code=$?
check "--repo で名指した repo の PR を merge する (exit ${code}): ${out}" "$([ "${code}" -eq 0 ] && [ "$(merged)" = 1 ] && [[ "${out}" == *"#7 merged into main (${MERGE:0:7})"* ]]; echo $?)"
check "gh の操作は全部、 名指した repo へ向く (GH_REPO)" "$([ -s "${FAKE_GH}/repos" ] && [ "$(sort -u "${FAKE_GH}/repos")" = acme/guard ]; echo $?)"
check "merge の記録は名指した repo の名前で書く" "$([ "$(tail -n 1 "${RECORDS}/pr-land.jsonl" | python3 -c 'import json, sys; print(json.load(sys.stdin)["repo"])')" = acme/guard ]; echo $?)"
check "元の branch は API で消し、 今いる folder の origin には触らない" "$(grep -q '^api -X DELETE repos/{owner}/{repo}/git/refs/heads/topic' "${FAKE_GH}/calls" && [ -n "$(git ls-remote --heads origin topic)" ] && [[ "${out}" == *"removed the merged branch topic from origin"* ]]; echo $?)"
scene named-url yes "${PASS}"
out="$(land https://github.com/acme/guard/pull/7)"; code=$?
check "PR の URL でも名指せる: repo と番号を URL から読む (exit ${code}): ${out}" "$([ "${code}" -eq 0 ] && [ "$(merged)" = 1 ] && grep -q '^api -X PUT repos/{owner}/{repo}/pulls/7/merge ' "${FAKE_GH}/calls" && [ "$(sort -u "${FAKE_GH}/repos")" = acme/guard ]; echo $?)"
scene named-tag yes "${PASS}"
out="$(land 7 --repo acme/guard --tag v1.0.0)"; code=$?
check "名指した repo には --tag を使えない (= tag は今いる folder の clone に打つ。 exit ${code})" "$([ "${code}" -eq 2 ] && [ "$(merged)" = 0 ] && [ -z "$(git tag -l v1.0.0)" ]; echo $?)"
scene named-bad yes "${PASS}"
out="$(land 7 --repo notarepo)"; code=$?
check "owner/name の形でない --repo は使い方の誤り (exit ${code})" "$([ "${code}" -eq 2 ] && [ "$(merged)" = 0 ]; echo $?)"

# --- workflow の無い公開の repo: merge しない (= 公開の repo は Actions で判定する) ---
scene public-none yes '[]'
echo PUBLIC > "${FAKE_GH}/visibility"; echo 0 > "${FAKE_GH}/workflows"
out="$(TIMEOUT=2 land 7)"; code=$?
check "workflow の無い公開の repo は merge しない (exit ${code}): ${out}" "$([ "${code}" -eq 1 ] && [ "$(merged)" = 0 ] && [[ "${out}" == *"public repo with no workflow"* ]]; echo $?)"

# --- gh が repo を読めない (= 口座がその repo を見られない): 待たずに止まる ---
scene unreadable yes "${PASS}"
rm -f "${FAKE_GH}/visibility" "${FAKE_GH}/workflows"
out="$(TIMEOUT=30 land 7)"; code=$?
check "repo を読めない時は検査を待たずに止まる (exit ${code}): ${out}" "$([ "${code}" -eq 1 ] && [ "$(merged)" = 0 ] && [ "$(grep -c '^pr checks' "${FAKE_GH}/calls")" = 0 ] && [[ "${out}" == *"could not read the repository"* ]]; echo $?)"

# --- workflow の在る private の repo: 今までどおり検査を待つ ---
scene private-with yes '[]' "${PASS}"
echo PRIVATE > "${FAKE_GH}/visibility"; echo 2 > "${FAKE_GH}/workflows"
out="$(land 7)"; code=$?
check "workflow の在る private の repo は検査を待ってから merge する (exit ${code}): ${out}" "$([ "${code}" -eq 0 ] && [ "$(merged)" = 1 ] && [ "$(grep -c '^pr checks' "${FAKE_GH}/calls")" = 2 ]; echo $?)"
check "検査を待った private の repo でも全部の試験は起こさない" "$([ ! -f "${FAKE_TASK_LOG}" ] && [ ! -e "${RECORDS}/merge-runs.jsonl" ]; echo $?)"

# --- workflow は在るが、 base への pull_request で走る物が無い (= 全部 workflow_dispatch だけ) ---
dispatch_only() {   # dispatch_only: 場面の wf/ を、 3 つの書き方の workflow_dispatch だけの 6 本にする
    rm -rf "${FAKE_GH}/wf"; mkdir -p "${FAKE_GH}/wf"; echo 6 > "${FAKE_GH}/workflows"
    printf 'name: a\non: workflow_dispatch\njobs: {}\n' > "${FAKE_GH}/wf/a.yml"
    printf 'name: b\non: [workflow_dispatch]\n' > "${FAKE_GH}/wf/b.yml"
    printf 'on:\n  workflow_dispatch:\n    inputs:\n      x:\n        type: string\n' > "${FAKE_GH}/wf/c.yaml"
    printf '"on":\n  - workflow_dispatch\n' > "${FAKE_GH}/wf/d.yml"
    printf "'on': {workflow_dispatch: {}}\\n" > "${FAKE_GH}/wf/e.yml"
    printf '# pull_request: is only a comment here\non:   # the trigger\n  workflow_dispatch: # pull_request\n' > "${FAKE_GH}/wf/f.yml"
}
asked_checks() { grep -c '^pr checks' "${FAKE_GH}/calls"; }
# 数えるのは、 先頭に検査がまだ 1 本も載っていない時だけ (= 1 回目に見た検査の一覧が空の時)
scene private-dispatch no '[]'
echo PRIVATE > "${FAKE_GH}/visibility"; dispatch_only
out="$(TIMEOUT=2 land 7)"; code=$?
check "private の repo で 6 本が全部 workflow_dispatch だけなら、 検査を 1 回見て待たずに merge へ進む (exit ${code}): ${out}" "$([ "$(asked_checks)" = 1 ] && [ "$(merged)" = 1 ] && [[ "${out}" == *"private repo with no workflow that runs on a pull request to main or a push to topic"* ]]; echo $?)"
scene private-one-pr no '[]' "${PASS}"
echo PRIVATE > "${FAKE_GH}/visibility"; echo 2 > "${FAKE_GH}/workflows"
printf 'on: workflow_dispatch\n' > "${FAKE_GH}/wf/a.yml"; printf 'on:\n  pull_request:\n  workflow_dispatch:\n' > "${FAKE_GH}/wf/c.yaml"
out="$(land 7)"; code=$?
check "private の repo で 1 本でも pull_request で走れば、 数えた後も今どおり検査を待つ (exit ${code}): ${out}" "$([ "$(asked_checks)" = 2 ] && [ "$(merged)" = 1 ] && grep -q '^api repos/{owner}/{repo}/contents/.github/workflows/c.yaml ' "${FAKE_GH}/calls"; echo $?)"
scene public-dispatch no '[]'
echo 2 > "${FAKE_GH}/workflows"; printf 'on: workflow_dispatch\n' > "${FAKE_GH}/wf/ci.yml"; printf 'on: [workflow_dispatch]\n' > "${FAKE_GH}/wf/b.yml"
out="$(TIMEOUT=2 land 7)"; code=$?
check "公開の repo で全部 workflow_dispatch だけなら止まる (exit ${code}): ${out}" "$([ "${code}" -eq 1 ] && [ "$(asked_checks)" = 1 ] && [ "$(merged)" = 0 ] && [[ "${out}" == *"public repo with no workflow that runs on a pull request to main"* ]]; echo $?)"

# --- on: の書き方ごとに、 PR (= base は main、 head は topic) の先頭に検査を作るかを読む (= 読み手を直に呼ぶ) ---
# 書き方を 1 本ずつ wait/ か nowait/ に置き、 束ごとに 1 回読む (= 数が合わない時だけ 1 本ずつ読んで名指す)
mkdir -p "${WORK}/forms/wait" "${WORK}/forms/nowait"
listens() {   # listens <作るか: wait|nowait> <名前> <workflow の本文>
    printf '%b' "$3" > "${WORK}/forms/$1/$2.yml"
}
judge_forms() {   # judge_forms <wait|nowait>: 束の全部が作る (wait) か、 全部が作らない (nowait) か
    local files=("${WORK}/forms/$1"/*.yml) each=0 got file
    [ "$1" = wait ] && each=1
    got="$(python3 "${READER}" --base main --head topic "${files[@]}")"
    check "on: の書き方 ${#files[@]} 本は全部 $1 (作る本数 ${got})" "$([ "${got}" = "$((each * ${#files[@]}))" ]; echo $?)"
    [ "${got}" = "$((each * ${#files[@]}))" ] && return
    for file in "${files[@]}"; do
        [ "$(python3 "${READER}" --base main --head topic "${file}")" = "${each}" ] \
            || echo "FAIL   on: の書き方 '$(basename "${file}" .yml)' は $1 でない"
    done
}
listens wait   string            'on: pull_request\n'
listens wait   string-quoted     'on: "pull_request_target"\n'
listens wait   list              'on: [push, pull_request]\n'
listens wait   list-block        'on:\n  - push\n  - pull_request\n'
listens wait   list-block-flush  'on:\n- push\n- pull_request\nname: x\n'
listens nowait list-flush-other  'on:\n- release\n- workflow_dispatch\njobs: {}\n'
listens wait   map               'on:\n  push:\n    branches: [main]\n  pull_request:\n    types: [opened, synchronize]\n'
listens wait   map-flow          'on: {push: {branches: [main]}, pull_request_target: {}}\n'
listens nowait string-other      'on: release\n'
listens nowait list-other        'on: [release, workflow_dispatch]\n'
listens nowait map-other         'on:\n  release:\n    types: [published]\n  push:\n    branches:\n      - main\n  schedule:\n    - cron: "0 0 * * *"\n'
listens nowait no-on             'name: reusable\njobs: {}\n'
# base の名前の絞り (= branches・branches-ignore。 pattern は GitHub の書き方)
listens wait   branch-named      'on:\n  pull_request:\n    branches: [main]\n'
listens nowait branch-other      'on:\n  pull_request:\n    branches:\n      - develop\n      - "release/**"\n'
listens wait   branch-glob       'on:\n  pull_request:\n    branches: ["ma*"]\n'
listens nowait branch-negated    'on:\n  pull_request:\n    branches: ["**", "!main"]\n'
listens nowait branch-ignored    'on:\n  pull_request:\n    branches-ignore: [main]\n'
listens wait   branch-not-ignored 'on:\n  pull_request:\n    branches-ignore: [develop]\n'
# head の branch (= topic) への push も PR の先頭に検査を作る (= 絞りは head の branch 名で当てる)
listens wait   push              'on: push\n'
listens wait   push-head         'on:\n  push:\n    branches: [topic]\n'
listens nowait push-main-only    'on:\n  push:\n    branches: [main]\n'
listens wait   push-not-ignored  'on:\n  push:\n    branches-ignore: [main]\n'
listens nowait push-tags-only    'on:\n  push:\n    tags: ["v*"]\n'
# 2 つ目の報告の形 (= workflow_dispatch だけで、 job は if: false)
listens nowait dispatch-if-false 'name: ci\non:\n  workflow_dispatch:\njobs:\n  run:\n    if: false\n    runs-on: ubuntu-latest\n    steps:\n      - run: task ci\n'
# 読めない形は「走る」 と数えて待つ (= 走る検査を待たずに merge すると赤のまま入る)
listens wait   anchor            'x: &t\n  pull_request:\non: *t\n'
listens wait   multi-document    'on: release\n---\non: pull_request\n'
listens wait   block-scalar      'on: |\n  push\n'
judge_forms wait
judge_forms nowait

finish
