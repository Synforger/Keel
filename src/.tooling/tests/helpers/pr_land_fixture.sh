# pr_land_fixture.sh - what the test-pr-land-*.sh scripts and test-pr-land.sh share: a throwaway origin and clone, a fake gh,
# a fake clock, fake kick commands, the platform list of the kick scenes, and `check`, `scene`, `land`, `merged`, `finish`.
# Sourced, not run: each script gets its own temporary folder, removed when it exits.
set -u
TOOLING="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
LAND="${TOOLING}/work/pr-land.sh"
WORK="$(cd -P "$(mktemp -d)" && pwd)"
trap 'rm -rf "${WORK}"' EXIT
fails=0
cases=0
check() {   # check <名前> <条件の終了コード>
    cases=$((cases + 1))
    [ "$2" -eq 0 ] || { echo "FAIL $1"; fails=$((fails + 1)); }
}

# --- 作り物の origin と repo ---
# ⚠ この機械の git 設定から切り離す (= 番人の test と同じ)。 切り離さないと、 作り物の commit が機械の
#    commit の検査で止まり、 「古い main」 と「merge の commit」 が同じ物になる (= tag の位置を見分けられない)
export GIT_CONFIG_GLOBAL="${WORK}/gitconfig" GIT_CONFIG_NOSYSTEM=1
: > "${GIT_CONFIG_GLOBAL}"
# 記録は temp の器の根へ、 全部の試験を起こしてしまった時の task は作り物へ (= 本物の state と試験に触らない)
export AGENT_PLATFORM_ROOT="${WORK}/platform" MERGE_FULL_RUN_TASK="${WORK}/task" FAKE_TASK_LOG="${WORK}/task.log"
RECORDS="${AGENT_PLATFORM_ROOT}/state/ci-runs"
printf '#!/bin/bash\n[ "$1" = --list-all ] && { echo "* ci:"; exit 0; }\necho "${PWD} ${TEST_SELECT:-} $*" >> "${FAKE_TASK_LOG}"\n' > "${WORK}/task"
chmod +x "${WORK}/task"
git init -q --bare "${WORK}/origin.git"
git init -q "${WORK}/repo"
cd "${WORK}/repo" || exit 2
git -c user.name=t -c user.email=t@example.invalid commit -q --allow-empty -m "old main"
git branch -M main
git remote add origin "${WORK}/origin.git"
git push -q origin main
OLD="$(git rev-parse HEAD)"
# merge の commit は別の clone から origin へ入る (= GitHub の上で merge された形。 手元はそれをまだ持っていない)
git clone -q -b main "${WORK}/origin.git" "${WORK}/elsewhere"
git -C "${WORK}/elsewhere" -c user.name=t -c user.email=t@example.invalid commit -q --allow-empty -m "the merge"
git -C "${WORK}/elsewhere" push -q origin main
MERGE="$(git -C "${WORK}/elsewhere" rev-parse HEAD)"
check "fixture: 古い main と merge の commit は別物で、 手元は古い側に居て merge の commit をまだ持っていない" \
    "$([ "${#OLD}" = 40 ] && [ "${#MERGE}" = 40 ] && [ "${OLD}" != "${MERGE}" ] && [ "$(git rev-parse HEAD)" = "${OLD}" ] \
        && ! git cat-file -e "${MERGE}^{commit}" 2>/dev/null \
        && [ "$(git ls-remote origin refs/heads/main | cut -f1)" = "${MERGE}" ]; echo $?)"

# --- 作り物の gh: checks は呼ばれるたびに次の 1 行、 merge は記録、 view は state の file ---
cat > "${WORK}/gh" <<'GH'
#!/bin/bash
S="${FAKE_GH}"
echo "$*" >> "${S}/calls"
[ -n "${GH_REPO:-}" ] && echo "${GH_REPO}" >> "${S}/repos"
# 網の切れ: 命令の頭の 2 語が drops の行と同じ呼びは、 その行を 1 本使って落ちる
if [ -f "${S}/drops" ]; then
    d="$(grep -nxF -- "$1 $2" "${S}/drops" | head -n 1 | cut -d: -f1)"
    if [ -n "${d}" ]; then
        sed "${d}d" "${S}/drops" > "${S}/drops.next"; mv "${S}/drops.next" "${S}/drops"
        echo 'Post "https://api.github.com/graphql": operation timed out' >&2; exit 1
    fi
fi
case "$1 $2" in
    "pr checks")
        # 検査ごとの秒 (= startedAt を頼まれた時): durations の file をそのまま答える。 無ければ読めない。 検査の数え (n) は進めない
        if [[ "$*" == *startedAt* ]]; then [ -f "${S}/durations" ] && cat "${S}/durations"; exit 0; fi
        n=$(cat "${S}/n" 2>/dev/null || echo 0); n=$((n + 1)); echo "${n}" > "${S}/n"
        # 待つ間に、 走っている台本の file を同じ実体のまま書き換える (= rewrite の file が台本の path を持つ場面だけ)
        [ -f "${S}/rewrite" ] && yes 'exit 97' | head -n 20000 > "$(cat "${S}/rewrite")"
        line="$(sed -n "${n}p" "${S}/checks")"; [ -n "${line}" ] || line="$(tail -n 1 "${S}/checks")"
        echo "${line}" ;;
    # 先頭の commit の走っている run の数: 呼ばれるたびに次の 1 行 (= runs の file が無ければ 0)
    "run list")
        # 先頭の run の中身 (= status・conclusion・event): 呼ばれるたびに head-runs の次の 1 行 (= JSON) へ、 頼まれた式を当てる。 file が無ければ空
        if [[ "$*" == *"--json status,conclusion,event "* ]]; then
            [ -f "${S}/head-runs" ] || exit 0
            h=$(cat "${S}/hn" 2>/dev/null || echo 0); h=$((h + 1)); echo "${h}" > "${S}/hn"
            line="$(sed -n "${h}p" "${S}/head-runs")"; [ -n "${line}" ] || line="$(tail -n 1 "${S}/head-runs")"
            [ "${line}" = unread ] && { echo "HTTP 403: API rate limit exceeded" >&2; exit 1; }
            printf '%s' "${line}" | jq -r "${!#}"; exit 0
        fi
        # merge の commit の run の今の姿 (= pass・fail・pending・none): 呼ばれるたびに merge-runs の次の 1 行。 file が無ければ何も答えない
        if [[ "$*" == *"--commit ${MERGE}"* ]]; then
            [ -f "${S}/merge-runs" ] || exit 0
            m=$(cat "${S}/mn" 2>/dev/null || echo 0); m=$((m + 1)); echo "${m}" > "${S}/mn"
            line="$(sed -n "${m}p" "${S}/merge-runs")"; [ -n "${line}" ] || line="$(tail -n 1 "${S}/merge-runs")"
            [ "${line}" = unread ] && { echo "HTTP 403: API rate limit exceeded" >&2; exit 1; }
            echo "${line}"; exit 0
        fi
        [ -f "${S}/runs" ] || { echo 0; exit 0; }
        r=$(cat "${S}/rn" 2>/dev/null || echo 0); r=$((r + 1)); echo "${r}" > "${S}/rn"
        line="$(sed -n "${r}p" "${S}/runs")"; [ -n "${line}" ] || line="$(tail -n 1 "${S}/runs")"
        [ "${line}" = unread ] && { echo "HTTP 403: API rate limit exceeded" >&2; exit 1; }
        echo "${line}" ;;
    "pr merge")
        if [ -f "${S}/merge.err" ]; then cat "${S}/merge.err" >&2; exit 1; fi
        [ -f "${S}/merges" ] && cp "${S}/state.after" "${S}/state"; exit 0 ;;
    "api -X")
        if [ -f "${S}/rest.err" ]; then cat "${S}/rest.err" >&2; exit 1; fi
        [ -f "${S}/merges" ] && cp "${S}/state.after" "${S}/state"; exit 0 ;;
    "pr diff") [ -f "${S}/diff" ] || exit 1; cat "${S}/diff" ;;
    "pr view")
        [ -f "${S}/missing" ] && exit 1
        if [[ "$*" == *"--json title "* ]]; then
            if [ -f "${S}/title" ]; then cat "${S}/title"; else echo "feat: something"; fi
        elif [[ "$*" == *"--json body "* ]]; then
            cat "${S}/body" 2>/dev/null
        elif [[ "$*" == *"--json headRefOid "* ]]; then
            # the head moves once a check was asked for, when the scene says so
            if [ -f "${S}/moves" ] && [ -f "${S}/n" ]; then cat "${S}/moves"; else cut -d' ' -f4 "${S}/state"; fi
        elif [[ "$*" == *mergedAt* ]]; then
            echo '{"mergedAt":"2026-12-07T05:10:00Z","commits":[{"committedDate":"2026-12-07T05:00:00Z"}]}'
        elif [[ "$*" == *"--json headRefOid,baseRefName,headRefName "* ]]; then
            read -r _ base _ head_at head < "${S}/state"; echo "${head_at} ${base} ${head}"
        elif [[ "$*" == *mergeStateStatus* ]]; then
            cat "${S}/mergestate" 2>/dev/null
        else
            cat "${S}/state"
        fi ;;
    # repo を引数で名指された時 (= `gh repo view <owner/name>`) は、 その名前を答える
    "repo view") if [[ "$*" == *nameWithOwner* ]]; then if [[ "${3:-}" != --* ]]; then echo "$3"; else echo o/r; fi; else [ -f "${S}/visibility" ] && cat "${S}/visibility"; fi ;;
    "api repos/{owner}/{repo}/git/ref/heads/topic") cut -d' ' -f4 "${S}/state" ;;
    "api repos/{owner}/{repo}/actions/workflows") [ -f "${S}/workflows" ] && cat "${S}/workflows" ;;
    # base の workflow の folder: 場面の wf/ の file を並べる (= wf/ が無ければ読めない)
    "api repos/{owner}/{repo}/contents/.github/workflows")
        echo "$*" | grep -q -- "-f ref=main" || exit 1
        [ -d "${S}/wf" ] || exit 1
        [ -f "${S}/wf.list" ] && { cat "${S}/wf.list"; exit 0; }
        for f in "${S}"/wf/*; do echo ".github/workflows/${f##*/}"; done ;;
    "api repos/{owner}/{repo}/contents/.github/workflows/"*)
        f="${S}/wf/${2##*/}"; [ -f "${f}" ] || exit 1; cat "${f}" ;;
    # commit の木: tree.<sha> の file を答える (= 無ければ読めない)。 check-runs と status は今までどおり何も答えない
    "api repos/{owner}/{repo}/commits/"*)
        case "$2" in */check-runs|*/status) exit 0 ;; esac
        [ -f "${S}/tree.${2##*/}" ] || exit 1
        cat "${S}/tree.${2##*/}" ;;
esac
GH
chmod +x "${WORK}/gh"
scene() {   # scene <名前> <merge が通るか: yes|no> <checks の行...>
    export FAKE_GH="${WORK}/$1"; mkdir -p "${FAKE_GH}"; shift
    local merges="$1"; shift
    printf '%s\n' "$@" > "${FAKE_GH}/checks"
    echo PUBLIC > "${FAKE_GH}/visibility"; echo 1 > "${FAKE_GH}/workflows"
    mkdir -p "${FAKE_GH}/wf"; printf 'on: pull_request\n' > "${FAKE_GH}/wf/ci.yml"
    # PR の元の branch (= topic) は、 PR の先頭 (= HEAD_AT、 既定は OLD) を指して origin に在る
    git push -q -f origin "${OLD}:refs/heads/topic"
    echo "OPEN main - ${HEAD_AT:-${OLD}} topic" > "${FAKE_GH}/state"
    if [ "${merges}" = yes ]; then touch "${FAKE_GH}/merges"; echo "MERGED main ${MERGE} ${HEAD_AT:-${OLD}} topic" > "${FAKE_GH}/state.after"; fi
    : > "${FAKE_GH}/calls"
}
# 取り込みを起こす命令は作り物 (= 呼ばれた時の、 merge の commit の run を読んだ回数を記録する。 kick.fail が在れば、 その中の数
# (= 空なら 0) 以上の回数を起こした後の呼びから落ちる)。 本物の launchctl は試験のどの場面でも呼ばれない。
# 呼ばれた時の更新の印 (= 器の根の state/platform/update-rerun) の古さ (秒。 無ければ none) を mark.log に 1 行足し、 印があれば
# 古い時刻へ戻す (= 更新が回の始まりを取った後の形。 2 回目の起こしが印を置き直したかが見える)
cat > "${WORK}/fake-kick" <<'KICK'
#!/bin/bash
before=$([ -f "${FAKE_KICK_LOG}" ] && wc -l < "${FAKE_KICK_LOG}" | tr -d ' ' || echo 0)
echo "after $(grep -c "^run list --commit ${MERGE}" "${FAKE_GH}/calls" 2>/dev/null) reads of the merge runs" >> "${FAKE_KICK_LOG}"
mark="${AGENT_PLATFORM_ROOT}/state/platform/update-rerun"
if [ -e "${mark}" ]; then
    python3 -c 'import os, sys, time; print(int(time.time() - os.stat(sys.argv[1]).st_mtime))' "${mark}" >> "${FAKE_MARK_LOG}"
    touch -t 200001010000 "${mark}"
else
    echo none >> "${FAKE_MARK_LOG}"
fi
if [ -f "${FAKE_KICK_FAIL}" ]; then
    from="$(cat "${FAKE_KICK_FAIL}")"
    [ "${before}" -ge "${from:-0}" ] && { echo "Could not find service" >&2; exit 113; }
fi
exit 0
KICK
chmod +x "${WORK}/fake-kick"
export FAKE_KICK_LOG="${WORK}/kick.log" FAKE_KICK_FAIL="${WORK}/kick.fail" FAKE_MARK_LOG="${WORK}/mark.log" MERGE
# もう 1 台の取り込みを起こす命令も作り物 (= 呼ばれた相手の名前を peer.log に 1 行ずつ足す。 peer.fail に `<名前> <数>` が在れば、 その名前を
# <数> 回起こした後の呼びから落ちる)。 本物の `tabs peer-update` は試験のどの場面でも呼ばれない
cat > "${WORK}/fake-peer-kick" <<'PEER'
#!/bin/bash
before=$(grep -cx "$1" "${FAKE_PEER_LOG}" 2>/dev/null)
echo "$1" >> "${FAKE_PEER_LOG}"
if [ -f "${FAKE_PEER_FAIL}" ]; then
    read -r name from < "${FAKE_PEER_FAIL}"
    [ "${name}" = "$1" ] && [ "${before:-0}" -ge "${from:-0}" ] && { echo "peer refused" >&2; exit 1; }
fi
exit 0
PEER
chmod +x "${WORK}/fake-peer-kick"
export FAKE_PEER_LOG="${WORK}/peer.log" FAKE_PEER_FAIL="${WORK}/peer.fail"
# 待った秒を測る時計は作り物 (= 呼ばれるたびに場面の clock の file の次の 1 行 (= 秒) を答え、 行が尽きたら最後の行を答える。
# file が無ければ 0。 本当に 60 秒待たずに、 長い待ちを作れる)
cat > "${WORK}/fake-clock" <<'CLOCK'
#!/bin/bash
c=$(cat "${FAKE_GH}/cn" 2>/dev/null || echo 0); c=$((c + 1)); echo "${c}" > "${FAKE_GH}/cn"
[ -f "${FAKE_GH}/clock" ] || { echo 0; exit 0; }
line="$(sed -n "${c}p" "${FAKE_GH}/clock")"; [ -n "${line}" ] || line="$(tail -n 1 "${FAKE_GH}/clock")"
echo "${line}"
CLOCK
chmod +x "${WORK}/fake-clock"
land() { AGENT_TIER=tiers/P0 PR_LAND_CLOCK="${WORK}/fake-clock" PR_LAND_KICK="${WORK}/fake-kick" PR_LAND_PEER_KICK="${WORK}/fake-peer-kick" PR_LAND_GH="${WORK}/gh" PR_LAND_INTERVAL=0 PR_LAND_TIMEOUT="${TIMEOUT:-30}" bash "${LAND}" "$@" 2>&1; }
# merge の頼みは REST の口。 author を決める時だけ gh pr merge
MERGE_CALL='^(pr merge|api -X PUT [^ ]*/merge) '
merged() { grep -cE "${MERGE_CALL}" "${FAKE_GH}/calls"; }
before_merge() { awk -v call="${MERGE_CALL}" '$0 ~ call { exit } { print }' "${FAKE_GH}/calls"; }
PASS='[{"bucket":"pass","name":"gates"}]'
PENDING='[{"bucket":"pending","name":"gates"}]'

KICKS() { [ -f "${FAKE_KICK_LOG}" ] && wc -l < "${FAKE_KICK_LOG}" | tr -d ' ' || echo 0; }
platform_entry() {   # platform_entry <name> <url> <path> <branch> [<欄>...]  (= 器の一覧に、 この 1 行だけの道具を書く。 path の folder は clone として作る)
    mkdir -p "${AGENT_PLATFORM_ROOT}/manifest" "${AGENT_PLATFORM_ROOT}/$3" "${AGENT_PLATFORM_ROOT}/config/platform"
    rm -f "${AGENT_PLATFORM_ROOT}/config/platform/repos.toml" "${FAKE_KICK_LOG}" "${FAKE_KICK_FAIL}" "${FAKE_MARK_LOG}"
    { printf '[[repo]]\nname = "%s"\nurl = "%s"\npath = "%s"\nbranch = "%s"\n' "$1" "$2" "$3" "$4"; shift 4; printf '%s\n' "$@"; } \
        > "${AGENT_PLATFORM_ROOT}/manifest/repos.toml"
}
tool_entry() { platform_entry r git@github.com:o/r.git tools/r "$@"; }   # tool_entry <branch> [<欄>...]

# 起こす前に、 更新の印を置く (= 無ければ state/platform ごと作り、 在れば mtime を今にする)。 fake-kick が呼ばれた時の印の古さを見る
MARK="${AGENT_PLATFORM_ROOT}/state/platform/update-rerun"
MARKS() { tr '\n' ' ' < "${FAKE_MARK_LOG}" 2>/dev/null; }   # 起こすたびの印の古さ (秒。 無ければ none) を 1 行に
fresh() { [ "$1" != none ] && [ "$1" -le 5 ]; }

trees() { echo "$1" > "${FAKE_GH}/tree.${MERGE}"; echo "$2" > "${FAKE_GH}/tree.${OLD}"; }   # trees <merge の木> <PR の先頭の木>

NOT_AGAIN="platform update not kicked again:"

finish() {   # the last line of every script: the count of cases, and exit 1 when one failed
    if [ "${fails}" -eq 0 ]; then
        echo "PASS: ${cases} cases"
    else
        echo "FAIL: ${fails}/${cases}"
        exit 1
    fi
}
