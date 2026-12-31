#!/bin/bash
# test-pr-land-checks.sh - pr-land.sh は、 検査を読めない token では「検査なし」 として待たずに、 理由つきで止まる。
# merge の前で終わる場面だけなので repo も送りも持たず、 作り物の gh 1 つで通す (= 着地の側は test-pr-land.sh)。 FAIL 1 行ずつ。
#
#   bash .tooling/tests/test-pr-land-checks.sh
set -u
LAND="$(cd "$(dirname "$0")/.." && pwd)/work/pr-land.sh"
WORK="$(mktemp -d)"
trap 'rm -rf "${WORK}"' EXIT
fails=0
cases=0
check() {   # check <名前> <条件の終了コード>
    cases=$((cases + 1))
    [ "$2" -eq 0 ] || { echo "FAIL $1"; fails=$((fails + 1)); }
}

cat > "${WORK}/gh" <<'GH'
#!/bin/bash
echo "$*" >> "${FAKE_CALLS}"
case "$1 $2" in
    "repo view") echo PRIVATE ;;
    "api repos/{owner}/{repo}/actions/workflows") echo 1 ;;
    "api repos/{owner}/{repo}/contents/.github/workflows") echo .github/workflows/ci.yml ;;
    "api repos/{owner}/{repo}/contents/.github/workflows/ci.yml") echo "on: pull_request" ;;
    "pr view") if [[ "$*" == *headRefName* ]]; then echo "7 main topic"; else echo 7; fi ;;
    "run list") echo "${FAKE_GOING:-0}" ;;
    "pr checks") if [ -n "${FAKE_CHECKS:-}" ]; then echo "${FAKE_CHECKS}"; exit 0; fi
                 if [ -n "${FAKE_PASS:-}" ]; then echo '[{"name":"gates","bucket":"pass"}]'; exit 0; fi
                 echo "${FAKE_ERROR}" >&2; exit 1 ;;
    "api repos/{owner}/{repo}/commits/7/check-runs") echo "${FAKE_HEAD_CHECKS:-0}" ;;
    "api repos/{owner}/{repo}/commits/7/status") echo 0 ;;
esac
GH
chmod +x "${WORK}/gh"
land() {    # land <gh が stderr に出す文>
    : > "${WORK}/calls"
    (cd "${WORK}" && FAKE_CALLS="${WORK}/calls" FAKE_ERROR="$1" PR_LAND_GH="${WORK}/gh" PR_LAND_INTERVAL=0 PR_LAND_TIMEOUT=2 \
        bash "${LAND}" 7 2>&1)
}
asked() { grep -c "^pr checks" "${WORK}/calls"; }
merges() { grep -cE "^api -X PUT [^ ]*/merge " "${WORK}/calls"; }

out="$(land "GraphQL: Resource not accessible by personal access token (node.statusCheckRollup)")"; code=$?
check "読めない token では 1 回で止まる (exit ${code}、 読み $(asked) 回)" "$([ "${code}" -eq 1 ] && [ "$(asked)" = 1 ]; echo $?)"
check "止まる理由と直し方を言う: ${out}" "$([[ "${out}" == *"could not read the checks"* ]] && [[ "${out}" == *"PR_LAND_GH"* ]]; echo $?)"
check "読めない時に merge しない" "$([ "$(merges)" = 0 ]; echo $?)"

out="$(land "no checks reported on the 'topic' branch")"; code=$?
check "検査がまだ無い時は今どおり待つ (exit ${code}、 読み $(asked) 回)" "$([ "${code}" -eq 1 ] && [ "$(asked)" -gt 1 ] && [[ "${out}" == *"no check was ever reported"* ]]; echo $?)"

# push の直後: gh pr checks は前の先頭の pass を返すが、 固定した先頭の sha にはまだ検査が無い (= 12-13 client #516)
out="$(FAKE_PASS=1 FAKE_HEAD_CHECKS=0 land "")"; code=$?
check "先頭の sha に検査が無い間は前の先頭の pass で merge しない (exit ${code}、 merge $(merges) 回)" "$([ "${code}" -eq 1 ] && [ "$(merges)" = 0 ] && [[ "${out}" == *"did not finish"* ]]; echo $?)"
out="$(FAKE_PASS=1 FAKE_HEAD_CHECKS=4 land "")"
check "先頭の sha に検査が在って全部通れば merge へ進む (merge $(merges) 回): ${out}" "$([ "$(merges)" -ge 1 ]; echo $?)"

# API の上限に当たった時: 「検査なし」 と読まず、 読めなかったと言って訊き直す
out="$(land "HTTP 403: API rate limit exceeded for user ID 1")"; code=$?
check "API の上限では「検査なし」 と言わず、 読めなかったと言う (exit ${code}、 読み $(asked) 回): ${out}" \
    "$([ "${code}" -eq 1 ] && [ "$(asked)" -gt 1 ] && [[ "${out}" == *"gh could not read the checks of #7"*"rate limit"* ]] && [[ "${out}" != *"no check was ever reported"* ]]; echo $?)"
check "API の上限の間は workflow も数えない" "$(! grep -q 'contents/.github/workflows' "${WORK}/calls"; echo $?)"

# 既定の間隔で訊く回数: sleep を作り物にして、 眠った秒の合計と gh を呼んだ回数から 1 時間あたりを出す
mkdir -p "${WORK}/bin"
printf '#!/bin/bash\necho "$1" >> "%s/slept"\n' "${WORK}" > "${WORK}/bin/sleep"
chmod +x "${WORK}/bin/sleep"
hourly() {  # hourly <gh の答えを決める環境変数...> - 1 時間 (= LIMIT 秒が在ればそれだけ) 待つ PR 1 本が gh を呼ぶ回数
    : > "${WORK}/calls"; : > "${WORK}/slept"
    (cd "${WORK}" && env -u PR_LAND_INTERVAL "$@" PATH="${WORK}/bin:${PATH}" FAKE_CALLS="${WORK}/calls" PR_LAND_GH="${WORK}/gh" PR_LAND_TIMEOUT="${LIMIT:-3600}" \
        bash "${LAND}" 7 >/dev/null 2>&1)
    wc -l < "${WORK}/calls" | tr -d ' '
}
times="$(hourly FAKE_CHECKS='[{"name":"gates","bucket":"pending"}]' FAKE_ERROR=)"
check "既定の間隔では、 検査を 1 時間待っても gh を呼ぶのは 300 回以下 (${times} 回)" "$([ "${times}" -gt 20 ] && [ "${times}" -le 300 ]; echo $?)"
longest="$(awk '{ if (at < 900 && $1 > most) most = $1; at += $1 + 1 } END { print most + 0 }' "${WORK}/slept")"
check "10 分かかる検査も、 15 分までは 5 秒以下の間隔で見る (一番長い間隔 ${longest} 秒)" "$([ "${longest}" -ge 1 ] && [ "${longest}" -le 5 ]; echo $?)"
times="$(hourly FAKE_PASS=1 FAKE_GOING=1 FAKE_ERROR=)"
check "載った検査が通って run を待つ間も 300 回以下 (${times} 回)" "$([ "${times}" -gt 20 ] && [ "${times}" -le 300 ]; echo $?)"
longest="$(awk '{ if (at < 180 && $1 > most) most = $1; at += $1 + 1 } END { print most + 0 }' "${WORK}/slept")"
check "最初の 3 分は 5 秒以下の間隔で見る (一番長い間隔 ${longest} 秒)" "$([ "${longest}" -ge 1 ] && [ "${longest}" -le 5 ]; echo $?)"
LIMIT=100 hourly FAKE_ERROR='Post "https://api.github.com/graphql": operation timed out' >/dev/null
longest="$(sort -n "${WORK}/slept" | tail -n 1)"
check "網の切れで読めなかった後は、 長く空けずに訊き直す (一番長い間隔 ${longest} 秒)" "$([ "${longest:-99}" -le 5 ]; echo $?)"
LIMIT=100 hourly FAKE_ERROR="HTTP 403: API rate limit exceeded for user ID 1" >/dev/null
longest="$(sort -n "${WORK}/slept" | head -n 1)"
check "API の上限で読めなかった後は 60 秒空ける (一番短い間隔 ${longest} 秒)" "$([ "${longest:-0}" -ge 60 ]; echo $?)"

if [ "${fails}" -eq 0 ]; then
    echo "PASS: ${cases} cases"
else
    echo "FAIL: ${fails}/${cases}"
    exit 1
fi
