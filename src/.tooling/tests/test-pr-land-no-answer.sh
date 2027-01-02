#!/bin/bash
# test-pr-land-no-answer.sh - pr-land.sh は、 答えない gh を決めた秒で諦めて訊き直し、 merge まで進む。 merge の頼みが答えない時は
# 頼み直さず、 PR の状態を読み直して決める。 場面ごとに作り物の gh 1 つで通し、 待つ場面は同時に流す。 FAIL 1 行ずつ。
#
#   bash .tooling/tests/test-pr-land-no-answer.sh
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
HEAD_SHA=1111111111111111111111111111111111111111
MERGE_SHA=2222222222222222222222222222222222222222

# --- 作り物の gh: hangs に `<呼びの頭の 2 語>` の行が在れば、 その行を 1 本使って答えずに待つ ---
# 待つ長さは、 上限が効かない時に試験が必ず終わる秒。 切られずに待ち終えた呼びは waited-out に残る
cat > "${WORK}/gh" <<'GH'
#!/bin/bash
S="${FAKE_GH}"
echo "$*" >> "${S}/calls"
hang() {
    local line
    line="$(grep -nxF -- "$1" "${S}/hangs" 2>/dev/null | head -n 1 | cut -d: -f1)"
    [ -n "${line}" ] || return 0
    sed "${line}d" "${S}/hangs" > "${S}/hangs.$$"; mv "${S}/hangs.$$" "${S}/hangs"
    sleep 12; echo "$1" >> "${S}/waited-out"; exit 1
}
case "$*" in
    "api -X PUT "*) [ -f "${S}/never" ] || touch "${S}/asked"; hang "api -X"; exit 0 ;;
esac
hang "$1 $2"
case "$*" in
    *"--json visibility"*) echo PUBLIC ;;
    *"--json nameWithOwner"*) echo o/r ;;
    *"/actions/workflows -q"*) echo 1 ;;
    *"--json headRefOid,baseRefName,headRefName"*) echo "${HEAD_SHA} main topic" ;;
    *"--json title"*) echo "feat: something" ;;
    "pr checks "*"--json name,bucket") echo '[{"bucket":"pass","name":"gates"}]' ;;
    "run list "*) echo 0 ;;
    *"/check-runs -q"*) echo 1 ;;
    *"/status -q"*) echo 0 ;;
    *"--json headRefOid -q"*) echo "${HEAD_SHA}" ;;
    *"--json state,"*)
        # 頼まれた merge は、 late の数だけ読まれた後に状態へ出る
        looks=$(($(cat "${S}/looks" 2>/dev/null || echo 0) + 1)); echo "${looks}" > "${S}/looks"
        if [ -f "${S}/asked" ] && [ "${looks}" -gt "$(cat "${S}/late" 2>/dev/null || echo 0)" ]; then
            echo "MERGED main ${MERGE_SHA} ${HEAD_SHA} topic"
        else echo "OPEN main - ${HEAD_SHA} topic"; fi ;;
    *) exit 1 ;;
esac
GH
chmod +x "${WORK}/gh"
export HEAD_SHA MERGE_SHA

start() {   # start <場面> [<答えない呼び>...]: 裏で 1 本流し、 出力と終了コードを場面の folder に残す
    local name="$1"; shift
    mkdir -p "${WORK}/${name}"
    printf '%s\n' "$@" > "${WORK}/${name}/hangs"
    ( cd "${WORK}" || exit 9
      FAKE_GH="${WORK}/${name}" PR_LAND_GH="${WORK}/gh" PR_LAND_GH_TIMEOUT=1 PR_LAND_INTERVAL=0 PR_LAND_TIMEOUT=30 \
        PR_LAND_KICK=true PR_LAND_PEER_KICK=true AGENT_PLATFORM_ROOT="${WORK}/root" \
        bash "${LAND}" 7 --repo o/r > "${WORK}/${name}/out" 2>&1
      echo "$?" > "${WORK}/${name}/code" ) &
}
out() { cat "${WORK}/$1/out"; }
code() { cat "${WORK}/$1/code"; }
asked() { grep -c '^api -X PUT ' "${WORK}/$1/calls"; }
cut_short() { [ ! -f "${WORK}/$1/waited-out" ] && ! grep -q . "${WORK}/$1/hangs"; }   # 待たせた呼びが全部来て、 全部切られた

mkdir -p "${WORK}/late" "${WORK}/never"
echo 2 > "${WORK}/late/late"
touch "${WORK}/never/never"
start checks "pr checks"
start before "repo view" "pr view"
start after-green "run list" "api repos/{owner}/{repo}/commits/${HEAD_SHA}/check-runs"
start merge "api -X"
start late "api -X"
start never "api -X"
start unreadable "pr view" "pr view" "pr view"
wait

check "検査の読みに gh が答えなければ、 諦めて理由を言い、 訊き直して merge する (exit $(code checks)): $(out checks)" \
    "$(cut_short checks && [ "$(code checks)" = 0 ] && [ "$(asked checks)" = 1 ] \
        && [[ "$(out checks)" == *"could not read the checks of #7 (no answer from gh in 1s); asking again"* ]]; echo $?)"
check "待つ前の読みに gh が答えなければ、 訊き直して merge する (exit $(code before)): $(out before)" \
    "$(cut_short before && [ "$(code before)" = 0 ] && [ "$(asked before)" = 1 ]; echo $?)"
check "緑の後の問いに gh が答えなければ、 通ったと読まずに訊き直して merge する (exit $(code after-green)): $(out after-green)" \
    "$(cut_short after-green && [ "$(code after-green)" = 0 ] && [ "$(asked after-green)" = 1 ]; echo $?)"
check "merge の頼みに答えが無くても、 入っていれば着地と読み、 頼み直さない (exit $(code merge)): $(out merge)" \
    "$(cut_short merge && [ "$(code merge)" = 0 ] && [ "$(asked merge)" = 1 ] && [[ "$(out merge)" == *"#7 merged into main (2222222)"* ]]; echo $?)"
check "merge が状態に出るのが遅れても、 読み直して着地と読む (exit $(code late)): $(out late)" \
    "$(cut_short late && [ "$(code late)" = 0 ] && [ "$(asked late)" = 1 ] && [[ "$(out late)" == *"#7 merged into main (2222222)"* ]]; echo $?)"
check "merge が入らないままなら、 答えが無かったと言って止まり、 頼み直さない (exit $(code never)): $(out never)" \
    "$(cut_short never && [ "$(code never)" = 1 ] && [ "$(asked never)" = 1 ] \
        && [[ "$(out never)" == *"#7 is OPEN after the merge was asked for (gh: no answer from gh in 3s"* ]]; echo $?)"
check "PR を読めないままなら、 答えが無かったと言って merge の前に止まる (exit $(code unreadable)): $(out unreadable)" \
    "$(cut_short unreadable && [ "$(code unreadable)" = 1 ] && [ "$(asked unreadable)" = 0 ] \
        && [[ "$(out unreadable)" == *"(not merged): no answer from gh in 1s"* ]]; echo $?)"

[ "${fails}" -eq 0 ] || { echo "test-pr-land-no-answer: ${fails} of ${cases} failed"; exit 1; }
echo "test-pr-land-no-answer: all ${cases} cases passed"
