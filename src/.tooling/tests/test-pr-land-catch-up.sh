#!/bin/bash
# test-pr-land-catch-up.sh - pr-land.sh は、 検査を待つ間に base が動いて PR が置いて行かれた時だけ、 GitHub に追いつかせて新しい検査を待つ
# (= 判定と頼みは lib/pr_catch_up.py)。 追いつかせなくてよい時・できない時・外から動いた時・落ちた時の先と、 gh を呼ぶ回数を見る。
# 作り物の gh (= 先頭の sha ごとに答えを file から読む) と、 temp に向けた器の根で通す。 網にも git にも出ない。 FAIL 1 行ずつ。
#
#   bash .tooling/tests/test-pr-land-catch-up.sh
set -u
LAND="$(cd "$(dirname "$0")/.." && pwd)/work/pr-land.sh"
# shellcheck source=helpers/pr_land_per_hour.sh
. "$(dirname "$0")/helpers/pr_land_per_hour.sh"
WORK="$(cd -P "$(mktemp -d)" && pwd)"
trap 'rm -rf "${WORK}"' EXIT
fails=0
cases=0
check() {   # check <名前> <条件の終了コード>
    cases=$((cases + 1))
    [ "$2" -eq 0 ] || { echo "FAIL $1"; fails=$((fails + 1)); }
}
sha() { printf "$1%.0s" {1..40}; }
OWN="$(sha a)"; SECOND="$(sha b)"; THIRD="$(sha c)"; FOURTH="$(sha d)"; BASE="$(sha e)"; MERGE="$(sha f)"
export OWN SECOND THIRD FOURTH BASE MERGE

# 作り物の gh: head の file が今の先頭。 update-branch を頼まれるたびに、 a → b → c → d と先頭を進める
cat > "${WORK}/gh" <<'GH'
#!/bin/bash
S="${FAKE_GH}"
echo "$*" >> "${S}/calls"
read -r head < "${S}/head"
of() { cat "${S}/$1" 2>/dev/null || echo "$2"; }     # of <file> <無い時の答え>
path="${2#repos/\{owner\}/\{repo\}/}"
case "$1 $2" in
    "repo view") if [[ "$*" == *nameWithOwner* ]]; then echo o/r; else echo PUBLIC; fi; exit ;;
    "run list") echo 0; exit ;;
    "pr checks")
        [[ "$*" == *startedAt* ]] && exit 0
        n=0; [ -f "${S}/n.${head}" ] && read -r n < "${S}/n.${head}"; n=$((n + 1)); echo "${n}" > "${S}/n.${head}"
        # the n-th line of the head's checks, else the last one; a head with no file has passed
        line=""; last='[{"name":"gates","bucket":"pass"}]'; i=0
        if [ -f "${S}/checks.${head}" ]; then
            while IFS= read -r each; do i=$((i + 1)); last="${each}"; [ "${i}" = "${n}" ] && { line="${each}"; break; }; done < "${S}/checks.${head}"
        fi
        echo "${line:-${last}}"; exit ;;
    "pr view")
        case "$*" in
            *headRefOid,baseRefName*) echo "${head} main topic" ;;
            *"--json headRefOid "*) echo "${head}" ;;
            *"--json title "*) echo "feat: something" ;;
            *mergedAt*) echo "{\"mergedAt\":\"2026-12-07T05:10:00Z\",\"commits\":[{\"oid\":\"${OWN}\",\"committedDate\":\"2026-12-07T05:00:00Z\"},{\"oid\":\"${SECOND}\",\"committedDate\":\"2026-12-07T05:09:00Z\"}]}" ;;
            *) if [ -f "${S}/merged" ]; then echo "MERGED main ${MERGE} ${head} topic"; else echo "OPEN main - ${head} topic"; fi ;;
        esac; exit ;;
    "api -X") touch "${S}/merged"; exit ;;
esac
case "${path}" in
    actions/workflows) echo 1 ;;
    pulls/7/update-branch)
        [ -f "${S}/refuse" ] && { cat "${S}/refuse" >&2; exit 1; }
        case "${head}" in "${OWN}") echo "${SECOND}" ;; "${SECOND}") echo "${THIRD}" ;; *) echo "${FOURTH}" ;; esac > "${S}/head"
        echo "${head}" > "${S}/parent.$(cat "${S}/head")"; echo '{}' ;;
    pulls/7) if [[ "$*" == *full_name* ]]; then of same-repo true; else echo "{\"sha\":\"${head}\"}"; fi ;;
    compare/main..."${BASE}") echo '{"ahead":0}' ;;
    compare/main...*) of "base.${path#compare/main...}" '{"behind":0,"moved_at":"2026-12-07T05:00:00Z"}' ;;
    commits/*/check-suites) s="${path#commits/}"; of "suites.${s%/*}" '["2026-12-07T05:01:00Z"]' ;;
    commits/*/check-runs) s="${path#commits/}"; if [[ "$*" == *conclusion* ]]; then of "failed.${s%/*}" 0; else echo 1; fi ;;
    commits/*/status) echo 0 ;;
    commits/*) if [[ "$*" == *parents* ]]; then of parents "[\"$(cat "${S}/parent.${path#commits/}")\",\"${BASE}\"]"; else echo tree; fi ;;
esac
GH
chmod +x "${WORK}/gh"

# 器の一覧: 取り込みが緑を待つ道具 r (= 作り物の gh が答える repo は o/r)
export AGENT_PLATFORM_ROOT="${WORK}/platform"
mkdir -p "${AGENT_PLATFORM_ROOT}/manifest" "${AGENT_PLATFORM_ROOT}/tools/r"
tool() { printf '[[repo]]\nname = "r"\nurl = "git@github.com:o/r.git"\npath = "tools/r"\nbranch = "main"\nauto_update = true\n%s\n' "$1" > "${AGENT_PLATFORM_ROOT}/manifest/repos.toml"; }
tool "require_ci = true"
PENDING='[{"name":"gates","bucket":"pending"}]'
PASS='[{"name":"gates","bucket":"pass"}]'
CANCEL='[{"name":"gates","bucket":"cancel"}]'
BEHIND='{"behind":1,"moved_at":"2026-12-07T05:02:00Z"}'      # 検査の組 (= 05:01) より後に base が動いた
scene() {   # scene <名前> - 先頭は OWN で、 3 回見る間は検査が走り、 その後に通る
    export FAKE_GH="${WORK}/$1"; mkdir -p "${FAKE_GH}"
    : > "${FAKE_GH}/calls"; echo "${OWN}" > "${FAKE_GH}/head"
    printf '%s\n' "${PENDING}" "${PENDING}" "${PENDING}" "${PASS}" > "${FAKE_GH}/checks.${OWN}"
}
land() {    # 別の repo として名指すので、 元の branch の掃除も作り物の gh を通る
    (cd "${WORK}" && PR_LAND_KICK=true PR_LAND_PEER_KICK=true PR_LAND_GH="${WORK}/gh" PR_LAND_INTERVAL=0 PR_LAND_TIMEOUT=20 bash "${LAND}" 7 --repo o/r "$@" 2>&1)
}
asked() { grep -c "pulls/7/update-branch" "${FAKE_GH}/calls"; }
looked() { grep -c "compare/main" "${FAKE_GH}/calls"; }
merged_head() { sed -n 's/^api -X PUT .*pulls\/7\/merge .*-f sha=\([0-9a-f]*\).*/\1/p' "${FAKE_GH}/calls"; }

# --- 既定の間隔で 1 時間待つ間に gh を呼ぶ回数 (= sleep は眠らない関数に替える)。 一番長い場面なので、 裏で流して最後に読む ---
scene hour; echo "${PENDING}" > "${FAKE_GH}/checks.${OWN}"
mkdir -p "${WORK}/hour-platform/manifest" "${WORK}/hour-platform/tools/r"     # 下の場面が一覧を書き換えるので、 別の一覧を読ませる
cp "${WORK}/platform/manifest/repos.toml" "${WORK}/hour-platform/manifest/repos.toml"
(cd "${WORK}" && sleep() { echo "sleep $1" >> "${FAKE_GH}/calls"; } && export -f sleep && unset PR_LAND_INTERVAL \
    && AGENT_PLATFORM_ROOT="${WORK}/hour-platform" PR_LAND_GH="${WORK}/gh" PR_LAND_TIMEOUT="${PER_HOUR_STOP_SEC}" bash "${LAND}" 7 --repo o/r >/dev/null 2>&1) &
hour_job=$!

# --- 待つ間に base が動いた: 追いつかせて、 新しい先頭の検査だけを待って merge する ---
scene moved; echo "${BEHIND}" > "${FAKE_GH}/base.${OWN}"
out="$(land)"; code=$?
check "置いて行かれた PR は 1 回追いつかせ、 新しい先頭を merge する (exit ${code}、 頼み $(asked) 回): ${out}" \
    "$([ "${code}" -eq 0 ] && [ "$(asked)" = 1 ] && [ "$(merged_head)" = "${SECOND}" ] && [[ "${out}" == *"main moved during the wait, so it was merged into the PR (aaaaaaa -> bbbbbbb)"* ]]; echo $?)"
check "頼みは、 待っている先頭の sha を名指す" "$(grep -q "update-branch -X PUT -f expected_head_sha=${OWN}" "${FAKE_GH}/calls"; echo $?)"
line="$(tail -n 1 "${AGENT_PLATFORM_ROOT}/state/ci-runs/pr-land.jsonl")"
check "merge の記録は、 追いつかせる前の先頭から数える: ${line}" "$([[ "${line}" == *'"caught_up": true'* ]] && [[ "${line}" == *'"push_to_merge_sec": 600'* ]]; echo $?)"

# --- 追いつかせなくてよい時 ---
scene fresh
out="$(land)"; code=$?
check "base を含む PR は今の先頭のまま merge する (exit ${code}): ${out}" "$([ "${code}" -eq 0 ] && [ "$(asked)" = 0 ] && [ "$(looked)" -ge 1 ] && [ "$(merged_head)" = "${OWN}" ]; echo $?)"
scene tested-later; echo "${BEHIND}" > "${FAKE_GH}/base.${OWN}"; echo '["2026-12-07T05:03:00Z"]' > "${FAKE_GH}/suites.${OWN}"
out="$(land)"; code=$?
check "検査が base の最後の動きより後に作られていれば、 追いつかせない (exit ${code}): ${out}" "$([ "${code}" -eq 0 ] && [ "$(asked)" = 0 ] && [ "$(merged_head)" = "${OWN}" ]; echo $?)"
scene no-suite; echo "${BEHIND}" > "${FAKE_GH}/base.${OWN}"; echo '[]' > "${FAKE_GH}/suites.${OWN}"
land >/dev/null
check "検査がまだ作られていなければ、 追いつかせない" "$([ "$(asked)" = 0 ] && [ "$(merged_head)" = "${OWN}" ]; echo $?)"
scene green; echo "${BEHIND}" > "${FAKE_GH}/base.${OWN}"; echo "${PASS}" > "${FAKE_GH}/checks.${OWN}"
land >/dev/null
check "もう緑なら base を見ずに merge する" "$([ "$(looked)" = 0 ] && [ "$(merged_head)" = "${OWN}" ]; echo $?)"

# --- 追いつかせる相手でない時: base を見に行かない ---
scene named; echo "${BEHIND}" > "${FAKE_GH}/base.${OWN}"
land --match-head "${OWN}" >/dev/null
check "--match-head で名指された先頭は動かさない" "$([ "$(looked)" = 0 ] && [ "$(merged_head)" = "${OWN}" ]; echo $?)"
scene author; echo "${BEHIND}" > "${FAKE_GH}/base.${OWN}"
land --author-email a@example.invalid >/dev/null
check "--author-email の時は commit を足さない" "$([ "$(looked)" = 0 ] && [ "$(asked)" = 0 ]; echo $?)"
tool "require_ci = false"; scene no-ci; echo "${BEHIND}" > "${FAKE_GH}/base.${OWN}"
land >/dev/null
check "取り込みが緑を待たない道具では見に行かない" "$([ "$(looked)" = 0 ] && [ "$(merged_head)" = "${OWN}" ]; echo $?)"
tool "require_ci = true"

# --- 追いつかせられない時: 今までどおり ---
scene conflict; echo "${BEHIND}" > "${FAKE_GH}/base.${OWN}"; echo "gh: merge conflict between base and head (HTTP 422)" > "${FAKE_GH}/refuse"
out="$(land)"; code=$?
check "GitHub が断れば、 理由を言って 1 回で諦め、 今の検査を待つ (exit ${code}、 頼み $(asked) 回): ${out}" \
    "$([ "${code}" -eq 0 ] && [ "$(asked)" = 1 ] && [ "$(merged_head)" = "${OWN}" ] && [[ "${out}" == *"could not be merged into the PR (gh: merge conflict"* ]]; echo $?)"
scene fork; echo "${BEHIND}" > "${FAKE_GH}/base.${OWN}"; echo false > "${FAKE_GH}/same-repo"
out="$(land)"
check "fork の PR には頼まない: ${out}" "$([ "$(asked)" = 0 ] && [ "$(merged_head)" = "${OWN}" ] && [[ "${out}" == *"its branch is in a fork"* ]]; echo $?)"
scene outside; echo "${BEHIND}" > "${FAKE_GH}/base.${OWN}"; echo "[\"${FOURTH}\"]" > "${FAKE_GH}/parents"
out="$(land)"; code=$?
check "頼んだ後の先頭が前の先頭と base の merge でなければ、 merge せずに止まる (exit ${code}): ${out}" \
    "$([ "${code}" -eq 1 ] && [ -z "$(merged_head)" ] && [[ "${out}" == *"the head of #7 moved from aaaaaaa to bbbbbbb during the wait"* ]]; echo $?)"

# --- 追いつかせた後の検査 ---
scene stale; echo "${BEHIND}" > "${FAKE_GH}/base.${OWN}"; printf '%s\n' "${CANCEL}" "${PENDING}" "${PASS}" > "${FAKE_GH}/checks.${SECOND}"
out="$(land)"; code=$?
check "前の先頭の打ち切られた検査を、 落ちたと読まない (exit ${code}): ${out}" "$([ "${code}" -eq 0 ] && [ "$(merged_head)" = "${SECOND}" ]; echo $?)"
scene red; echo "${BEHIND}" > "${FAKE_GH}/base.${OWN}"; echo '[{"name":"gates","bucket":"fail"}]' > "${FAKE_GH}/checks.${SECOND}"; echo 1 > "${FAKE_GH}/failed.${SECOND}"
out="$(land)"; code=$?
check "新しい先頭の検査が落ちれば merge しない (exit ${code}): ${out}" "$([ "${code}" -eq 1 ] && [ -z "$(merged_head)" ] && [[ "${out}" == *"a check failed on #7: gates"* ]]; echo $?)"
scene own-red; echo '[{"name":"gates","bucket":"fail"}]' > "${FAKE_GH}/checks.${OWN}"
land >/dev/null; code=$?
check "追いつかせる前に落ちた検査は、 今までどおりすぐ止まる (exit ${code})" "$([ "${code}" -eq 1 ] && [ -z "$(merged_head)" ]; echo $?)"
scene restless
for each in "${OWN}" "${SECOND}" "${THIRD}" "${FOURTH}"; do
    echo "${BEHIND}" > "${FAKE_GH}/base.${each}"; printf '%s\n' "${PENDING}" "${PENDING}" "${PASS}" > "${FAKE_GH}/checks.${each}"
done
land >/dev/null; code=$?
check "base が動き続けても、 2 回までで merge に着く (exit ${code}、 頼み $(asked) 回)" "$([ "${code}" -eq 0 ] && [ "$(asked)" = 2 ] && [ "$(merged_head)" = "${THIRD}" ]; echo $?)"

wait "${hour_job}"
times="$(per_hour "${WORK}/hour/calls" .)"; base_looks="$(per_hour "${WORK}/hour/calls" compare/main)"
check "base を見ても、 1 時間待つ間に gh を呼ぶのは 300 回以下 (${times} 回、 うち base ${base_looks} 回)" "$([ "${base_looks}" -gt 10 ] && [ "${times}" -le 300 ]; echo $?)"

if [ "${fails}" -eq 0 ]; then
    echo "PASS: ${cases} cases"
else
    echo "FAIL: ${fails}/${cases}"
    exit 1
fi
