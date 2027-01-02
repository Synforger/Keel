#!/bin/bash
# =============================================================================
# pr-land.sh — PR を、 検査が通ったのを確かめてから merge し、 merge されたのを確かめてから tag を打つ
# =============================================================================
#   bash <エージェントの folder>/.tooling/work/pr-land.sh <PR 番号か PR の URL> [--repo <owner/name>] [--squash|--merge] [--tag <名前>]
#       [--keep-branch] [--match-head <sha>] [--subject <text>] [--body-file <file>] [--author-email <住所>]
#   (= 既定は、 その PR の repo の中で打つ。 型へ上げた PR なら型の worktree の中。 merge の仕方の既定は --squash。
#   別の repo の PR (= 番人など) は、 今いる folder が何の repo でも、 `--repo <owner/name>` か PR の URL
#   (`https://github.com/<owner>/<name>/pull/<番号>`) で名指して merge する。 名指した時は gh の操作が全部その repo へ向き、
#   元の branch の掃除も API で行う。 `--tag` は今いる folder の clone に打つので、 名指した repo とは一緒に使えない。
#   gh の口座は今いる folder の direnv が決める。 別の持ち主の repo は、 その持ち主の folder の口座を `PR_LAND_GH` で渡す)
#
# 何のために在るか (= 手で続けて打って 2 種類の誤りが出た):
#   - 検査の結果を見ないまま merge した。 PR を作った直後は検査がまだ 1 つも登録されておらず、
#     `gh pr checks --watch` は「検査なし」 で即座に戻る。 続けて打った merge がそのまま通る
#   - merge されていないのに tag を打った。 merge が衝突で止まっても、 続けて打った tag は古い main に付く
#
# やること:
#   0. その番号の PR が対象の repo (= 名指した repo、 無ければ今いる folder の repo) に無ければ、 待たずに止まる
#   1. 検査が 1 つ以上登録され、 全部が終わるまで待つ。 1 つでも落ちていれば止まる (= merge しない)。 飛ばした検査だけの間は、
#      走る検査がまだ登録されていないと読んで待つ。 gh が読めなかった回 (= API の上限など) は「検査なし」 と数えず、 1 行言って訊き直す。
#      通った時は `pr-land: #<n> checks passed (<数>) after <待った秒>s`、 落ちて止まる時も `after <待った秒>s` を添える
#      (= 待ちが妥当かを、 出力だけを読むタブが決められるように)。 待ちが WAIT_BREAKDOWN_SEC (= 60 秒) を超えた通った時だけ、
#      続けて `pr-land: #<n> the checks that took longest: <名前> <秒>s, ...` を、 検査ごとの startedAt から completedAt までの
#      秒が長い順に 3 本まで言う (= 秒を読めない時は `pr-land: #<n> the checks' own seconds could not be read`。 merge は止めない)
#      ただし private の repo で、 PR の先頭に検査を作る workflow (= base への pull request か、 head の branch への push で
#      走る物) が 1 本も無い時は待たない (= 検査は来ない。 決まりでは、 private の repo の検査は merge の前に手元で流す `task ci` (= 差分から選んだ試験) で、
#      それを流してから打つ)。 公開の repo は Actions の結果で判定するので、 検査を作る workflow が無ければ止まる。
#      private の repo で、 載っている検査が全部飛ばした物で、 先頭の run も全部飛ばされて終わっている時 (= workflow が private の repo で
#      自分を飛ばす形) も、 走る検査は来ないので待たずに merge へ進み、 `pr-land: #<n> no check ran: ...` と言う (= 通ったとは言わない)
#      作るかを数えるのは、 先頭に検査がまだ 1 本も載っていない時だけ (= 載っていれば数えずに待つ)。 base の
#      `.github/workflows/` の各 file の `on:` を lib/pr_workflows.py で読み、 読めない file と、 folder を読めない時は
#      作ると数える (= 待つ側に倒す。 空待ちは遅いだけだが、 来る検査を待たずに merge すると赤のまま入る)
#      gh が repo の公開・非公開を読めない時は、 待たずに止まる (= 使っている口座がその repo を見られないので、
#      検査も読めず、 待っても必ず時間切れになる)。 網の切れで落ちた読みは READ_TRIES 回まで訊き直し、 それでも読めなければ gh の言った理由を添えて止まる
#      The head is read before the wait, and only that head is merged: a head that moved during the wait was
#      not checked, so the script stops (--match-head names the head the caller read). --subject and --body-file
#      set the merge commit's text on both ways of merging
#   1a. 検査を待つ前に、 題が fix の PR が既に在る試験の期待の行を消すか書き換えていないかを見る。 していて、 本文に
#      `Expectation-change: <どこで決まったか、 または元の期待が誤りだった訳>` の行が無ければ止まる (= 判定は lib/expectation_change.py)。
#      差分を読めない時も、 その行が無ければ止まる
#   1b. 待つ間に base が動き、 今の検査が base の最後の動きより前に作られた物なら、 GitHub に base を PR へ merge させ (update-branch)、
#      新しい先頭の検査だけを待つ (= 置いて行かれたまま merge すると、 器の取り込みが base の検査をもう 1 回待つ)。 した時は
#      `pr-land: #<n> <base> moved during the wait, ...` と言う。 判定と頼みは lib/pr_catch_up.py。 するのは、 取り込みが Actions の緑を待つ
#      器の道具だけで、 MAX_CATCH_UPS 回まで。 検査が通った後の動きでは、 今の先頭のまま merge する (= 着く時刻が同じ)。 衝突・fork・
#      GitHub が断った時は 1 行言って今の検査を待ち続け、 外から動いた先頭は今までどおり merge せずに止まる。 --match-head (= 呼んだ側が
#      読んだ先頭だけを入れる) と --author-email (= 足される commit に口座の住所が載りうる) の時はしない
#   2. merge して、 PR の状態が MERGED になったのを読んで確かめる。 なっていなければ、 gh が最後に出した 1 行を
#      添えて止まる。 merge は REST の口へ PR の先頭の sha を付けて 1 回だけ頼む (= `gh pr merge` は頼む前に PR を読み直すので、
#      緑の後の待ちが伸びる。 GitHub の側に処理中の merge が残っている時に「Merge already in progress」 と断られるのも、 その口だけ)。
#      頼みに gh が答えないまま上限が来た時は、 頼み直さずに状態だけを読み直す (= 切れた頼みは、 入っていることも入っていないことも在る)。
#      `--author-email` の時だけは、 REST の口が author を受けないので `gh pr merge` で頼む。
#      確かめたら `pr-land: #<n> merged into <base> (<7 桁>)` を言い、 次の順で進む (= 取り込みを本番へ早く入れるため、 起こしを一番先に打つ。
#      起こしは branch の掃除と merge の記録の結果を使わないので、 それらは起こしの後。 起こしに要る repo の名前は検査を待つ前に読んである)
#      (a) merge した repo が器の道具 (= 器の設定の道具のうち、 `url` の末尾の repo の名前が merge した repo と同じ物で、
#      その `path` に clone が在り、 `auto_update` の道具で、 追う branch が merge した base) なら、 その機械の取り込み
#      (= launchd の `com.synforger.platform-update`、 10 分ごと) を `launchctl kickstart` で 1 回すぐ起こす
#      (= 次の定期を待たずに本番へ入る)。 取り込みは別の取り込みの最中に起こされると lock を待たずに抜けるので、
#      待たせる起動はせず launchd に任せる (= 走っている最中の kickstart は何もしない)。
#      起こす前 (= 1 回目も 2 回目も) に、 器の根の `state/platform/update-rerun` を作るか mtime を今にする (= 更新が走っている最中に
#      起こしても、 その回の終わりにもう 1 回回してもらう印。 `state/platform/` が無ければ作る。 置けなくても起こしは打ち、
#      `pr-land: rerun mark not placed: <理由>` の 1 行を言う。 起こさない時は置かない)
#      起こした時は `pr-land: kicked the platform update for <道具>`、 起こさなかった時 (= 道具でない・追わない branch・
#      clone が無い・plist が無い・命令が落ちた) は `pr-land: platform update not kicked: <理由>` の 1 行を言う
#      (b) もう 1 台の機械の取り込みも、 同じ時に起こす (= 10 分ごとの見回りを待たずに、 自宅への配備まで入る)。 起こす相手は、 器の
#      `config/claude-pwa-client/config.json` の `agent_message_peers` の名前の全部 (= 固定で書かない) で、 1 台ずつ `tabs peer-update <名前>`
#      (= 相手の backend に、 器の更新を起こすことだけを頼む口。 終了コード 0 = 起こした、 0 以外 = 起こせなかった。 標準エラーに理由) を打つ。
#      起こした時は `pr-land: kicked the platform update on <名前>`、 起こせなかった時 (= 相手が 1 台も無い・設定を読めない・命令が無い・
#      命令が落ちた) は `pr-land: peer update not kicked: <理由>` の 1 行を言い、 merge と後の手は止めない。 この機械の plist が無くても
#      相手へは起こす。 pr-land を通らない merge は、 相手の 10 分ごとの見回りが受ける
#      (c) 元の branch が remote に残っていれば消す (= `gh pr merge --delete-branch` は、 その branch が別の
#      作業場所で開かれている時や repo の設定によって、 何も言わずに残すことがある)。 origin に訊けない時と消せない時は
#      `pr-land: could not ...` の 1 行を言って先へ進む
#      (d) merge が済んだら、 器の state/ci-runs/pr-land.jsonl に 1 行 (= 検査を待った秒・緑を読んだ時刻・PR の先頭の commit から merge までの秒・merge を打った階層) を
#      書く (= merge_full_run.py after-merge。 書くだけで、 全部の試験は起こさない。 書けない時も merge は止めずに stderr に 1 行)。
#      全部の試験は、 区切り・版を出す前・洗い出しが要る時・長く回していない時に、 タブが `merge_full_run.py run` を手で打つ
#      (e) merge の commit の木が PR の先頭の commit の木と違う時 (= base が進んでいて、 取り込みは merge の commit の
#      Actions の run が済むまで取らない) だけ、 (a)(b) で 1 台でも起こせていれば、 (c)(d) の後に merge の commit の run が全部 completed に
#      なるまで待ち (= 上限は PR_LAND_TIMEOUT。 run が 1 本も来ない時は 60 秒 (= PR_LAND_TIMEOUT が短ければそれ) で切る。 待ちが
#      WAIT_BREAKDOWN_SEC を超えたら `pr-land: waited <秒>s for the runs on <merge の commit の 7 桁>` と言う)、 全部通ったら
#      この機械をもう 1 回起こして `pr-land: kicked the platform update again after the checks of <merge の commit の 7 桁>` と言う。
#      木が同じ時は、 PR で緑だった木がそのまま取られるので待たない。 run が赤の時・打ち切られた時・上限で切れた時・run が来ない時・run を読めない時・木を読めない時・2 回目の命令が落ちた時は
#      起こさず `pr-land: platform update not kicked again: <理由>` の 1 行を言う。 どの場合も merge と後の手は止めない
#      相手へも、 この機械の 2 回目の起こしと同じ時に 1 回起こし直し
#      `pr-land: kicked the platform update on <名前> again after the checks of <7 桁>` (起こせなければ `peer update not kicked again: <名前>: <理由>`) と言う
#   3. --tag が在れば、 その PR の merge commit に tag を打って push する (= 2 が通った時だけ)
#
# 待つ間にこの file が書き換わっても (= 別のタブの直し・型の取り込み)、 始めた時の中身のまま終わる: 本文は全部 `main` の中に在り、
# bash は関数を読み切ってから走らせる。 `main` の外に手を足すと、 そこは書き換わった後の中身で走る
#
# 終了コード: 0 = 着地した / 1 = 止まった (= 理由を 1 行) / 2 = 使い方の誤り
# 調整 (= 環境変数): PR_LAND_TIMEOUT (= 検査を待つ上限の秒、 既定 900) / PR_LAND_INTERVAL (= 見に行く間隔の秒。 書かなければ、 待ちの最初の 180 秒は 3 秒、 900 秒までは 5 秒、 その後は 60 秒、 API の上限で読めなかった後も 60 秒 (= 網の切れで読めなかった時は、 読めた時と同じ間隔)。 180 秒の後は、 1 回の見で gh を 2 回呼ぶ間だけ倍にする。 検査が全部通って run の片付けだけが残る間は、 最初の 4 回だけ 1 秒。
#   API の上限は口座ごとに 1 時間 5,000 回で全部のタブが分け合うので、 1 本が 1 時間に呼ぶ回数を 300 以下に保つ)
#   PR_LAND_GH (= gh の代わりに呼ぶコマンド。 既定は、 direnv が効く場所なら `direnv exec . gh`、 でなければ `gh`)
#   PR_LAND_KICK (= 取り込みを起こす代わりに呼ぶコマンド。 既定は `launchctl kickstart gui/<uid>/com.synforger.platform-update`。
#   差し替えた時は plist の有無を見ない) / PR_LAND_PEER_KICK (= もう 1 台を起こす代わりに呼ぶコマンド。 既定は `tabs peer-update`。
#   末尾に相手の名前を 1 つ付けて呼ぶ。 試験が本物の相手を叩かない) / AGENT_PLATFORM_ROOT (= 器の根。 既定は ~/agent-platform。 印もここへ置く)
#   PR_LAND_GIT_TIMEOUT (= origin と話す git の 1 回を待つ上限の秒、 既定 60。 網が切れると git は自分では諦めないので、 `timeout` で切る)
#   PR_LAND_GH_TIMEOUT (= gh の読みの 1 回を待つ上限の秒、 既定 20。 merge の頼みだけはその 3 倍。 切れた読みは、 網の切れと同じに訊き直す)
#   PR_LAND_CLOCK (= 待った秒を測る時計の代わりに呼ぶコマンド。 今の時刻を秒の 1 つの数で出す。 既定は `date +%s`。 試験が待たずに長い待ちを作る)
# =============================================================================
set -uo pipefail

main() {
usage() { echo "usage: pr-land.sh <PR number or PR URL> [--repo <owner/name>] [--squash|--merge] [--tag <name>] [--keep-branch] [--match-head <sha>] [--subject <text>] [--body-file <file>] [--author-email <address>]" >&2; exit 2; }
how="--squash"; tag=""; keep=0; pr=""; named=""; subject=""; body_file=""; author=""; repo=""
while [ $# -gt 0 ]; do
    case "$1" in
        --repo) [[ "${2:-}" =~ ^[^/[:space:]]+/[^/[:space:]]+$ ]] || usage; repo="$2"; shift ;;
        https://*/pull/[0-9]*)
            [[ "$1" =~ ^https://([^/]+)/([^/]+)/([^/]+)/pull/([0-9]+)/?$ ]] || usage
            repo="${BASH_REMATCH[2]}/${BASH_REMATCH[3]}"; pr="${BASH_REMATCH[4]}"
            [ "${BASH_REMATCH[1]}" = "github.com" ] || repo="${BASH_REMATCH[1]}/${repo}" ;;
        --squash|--merge) how="$1" ;;
        --tag) [ -n "${2:-}" ] || usage; tag="$2"; shift ;;
        --keep-branch) keep=1 ;;
        --match-head) [[ "${2:-}" =~ ^[0-9a-f]{40}$ ]] || usage; named="$2"; shift ;;
        --subject) [ -n "${2:-}" ] || usage; subject="$2"; shift ;;
        --body-file) [ -f "${2:-}" ] && [ -r "$2" ] || usage; body_file="$2"; shift ;;
        --author-email) [ -n "${2:-}" ] || usage; author="$2"; shift ;;   # 公開の repo で merge の author を noreply に固定する
        [0-9]*) pr="$1" ;;
        *) usage ;;
    esac
    shift
done
[ -n "${pr}" ] || usage
if [ -n "${repo}" ]; then
    [ -z "${tag}" ] || usage   # tag は今いる folder の clone に打つので、 名指した repo とは使えない
    export GH_REPO="${repo}"   # gh の pr・run・api (= {owner}/{repo} の置き換えも) は、 全部この repo へ向く
fi

TIMEOUT="${PR_LAND_TIMEOUT:-900}"
# 見に行く間隔の秒 (= 待ちの最初の EARLY_SEC の間・MID_SEC まで・その後・API の上限で読めなかった後)。 検査は 60〜140 秒で終わる物と
# 10 分前後で終わる物が在り、 間隔の分だけ緑の後の merge が遅れるので、 どちらの間も短く見る
EARLY_SEC=180
EARLY_INTERVAL=3
MID_SEC=900
MID_INTERVAL=5
LATE_INTERVAL=60
LIMITED_INTERVAL=60
pause_sec() {   # pause_sec <これまで待った秒> <今の読み> [1 回の見で gh を呼ぶ回数、 既定 1]
    if [ -n "${PR_LAND_INTERVAL:-}" ]; then echo "${PR_LAND_INTERVAL}"
    elif [ "$2" = unread ] && grep -qiE "rate limit|HTTP 429" "${gh_err}"; then echo "${LIMITED_INTERVAL}"
    elif [ "$1" -lt "${EARLY_SEC}" ]; then echo "${EARLY_INTERVAL}"
    elif [ "$1" -lt "${MID_SEC}" ]; then echo "$((MID_INTERVAL * ${3:-1}))"
    else echo "$((LATE_INTERVAL * ${3:-1}))"; fi
}
if [ -n "${PR_LAND_GH:-}" ]; then
    read -r -a GH <<< "${PR_LAND_GH}"
elif command -v direnv >/dev/null 2>&1 && direnv exec . true >/dev/null 2>&1; then
    GH=(direnv exec . gh)      # path で決まる認証を使う (= 素の gh は別の口座のことがある)
else
    GH=(gh)
fi
# gh の 1 回は全部これで呼ぶ (= 答えない相手を上限の秒で諦める。 gh は自分では諦めない)。 gh は 1〜2 秒で答えるので、 読みの上限はその 10 倍
GH_TIMEOUT="${PR_LAND_GH_TIMEOUT:-20}"
MERGE_TIMEOUT=$((GH_TIMEOUT * 3))
if command -v timeout >/dev/null 2>&1; then LIMIT=(timeout -k 5); else LIMIT=(); fi
gh_within() {   # gh_within <上限の秒> <gh の引数...>
    local limit="$1"; shift
    if [ "${#LIMIT[@]}" -gt 0 ]; then "${LIMIT[@]}" "${limit}" "${GH[@]}" "$@"; else "${GH[@]}" "$@"; fi
}
timed_out() { [ "$1" -eq 124 ] || [ "$1" -eq 137 ]; }   # timeout が切った時の終了コード
gh_err="$(mktemp)"
# gh の読み。 stderr を gh_err に残す。 切られた gh は何も言わず、 空の stderr は「検査がまだ無い」 と読まれるので、 理由をここで書く
gh_read() {
    local code
    gh_within "${GH_TIMEOUT}" "$@" 2>"${gh_err}"; code=$?
    timed_out "${code}" && echo "no answer from gh in ${GH_TIMEOUT}s" >> "${gh_err}"
    return "${code}"
}
gh_() { gh_within "${GH_TIMEOUT}" "$@" 2>/dev/null; }
answers="$(mktemp -d)"
trap 'rm -rf "${gh_err}" "${answers}"' EXIT
# gh の答えを出す。 読めなかった時 (= API の上限・網の切れ) は 1 で返り、 空の答えと分ける。 この口座に読む権限が無い時は
# 訊き直しても読めないので、 空の答えとして 0 で返る
ask_gh() {
    gh_read "$@" && return 0
    grep -qE "Resource not accessible|HTTP 404" "${gh_err}"
}
# gh の stderr の最後の 1 行 (= direnv が出す読み込みの行は除く)
last_error_line() { printf '%s\n' "$1" | grep -v 'direnv: ' | sed '/^[[:space:]]*$/d' | tail -n 1; }
# 1 回の答えで先を決める読み。 網の切れで落ちた回は READ_TRIES 回まで訊き直す (= 無い物と権限の無い物は、 訊き直しても同じなので 1 回)。
# 読めなければ 1 で返り、 gh の言った理由は gh_err に残る
READ_TRIES=3
READ_PAUSE=2
read_gh() {
    local try said
    for ((try = 1; try <= READ_TRIES; try++)); do
        said="$(ask_gh "$@")" && { printf '%s\n' "${said}"; return 0; }
        grep -q "Could not resolve to" "${gh_err}" && return 1
        [ "${try}" -lt "${READ_TRIES}" ] && sleep "${PR_LAND_INTERVAL:-${READ_PAUSE}}"
    done
    return 1
}
# 直前の read_gh が網の切れで読めなかった時の理由 (= 無い物・権限の無い物・読めた時は空)
read_failure() { grep -qE "Could not resolve to|Resource not accessible|HTTP 404" "${gh_err}" || last_error_line "$(cat "${gh_err}")"; }
# `gh repo view` だけは GH_REPO を読まないので、 名指した repo を引数で渡す
repo_view() { read_gh repo view ${repo:+"${repo}"} "$@"; }
if [ -n "${PR_LAND_CLOCK:-}" ]; then read -r -a CLOCK <<< "${PR_LAND_CLOCK}"; else CLOCK=(date +%s); fi
now_sec() { "${CLOCK[@]}"; }
# 待ちがこれより長いと、 待った中身を 1 行足す (= 検査は 1 分に収まる物が多く、 1 分を超えた待ちが妥当かをタブが決められるように)
WAIT_BREAKDOWN_SEC=60
UPDATE_LABEL="com.synforger.platform-update"
UPDATE_PLIST="${HOME}/Library/LaunchAgents/${UPDATE_LABEL}.plist"
PLATFORM_ROOT="${AGENT_PLATFORM_ROOT:-${HOME}/agent-platform}"
# 走っている最中の更新に「終わったらもう 1 回」 を頼む印 (= 器の根からの path。 更新の側の約束と同じ file)
RERUN_MARK_FILE="state/platform/update-rerun"
if [ -n "${PR_LAND_KICK:-}" ]; then
    read -r -a KICK <<< "${PR_LAND_KICK}"
else
    KICK=(launchctl kickstart "gui/$(id -u)/${UPDATE_LABEL}")
fi
if [ -n "${PR_LAND_PEER_KICK:-}" ]; then
    read -r -a PEER_KICK <<< "${PR_LAND_PEER_KICK}"
else
    PEER_KICK=(tabs peer-update)
fi
stop() { echo "pr-land: stopped — $1" >&2; exit 1; }
# origin と話す git は全部これで呼ぶ (= 答えない相手を GIT_TIMEOUT 秒で諦める。 TERM で止まらなければ 5 秒後に KILL)
GIT_TIMEOUT="${PR_LAND_GIT_TIMEOUT:-60}"
if [ "${#LIMIT[@]}" -gt 0 ]; then
    GIT_NET=("${LIMIT[@]}" "${GIT_TIMEOUT}" git)
else
    GIT_NET=(git)
    echo "pr-land: the command timeout is not installed, so git and gh wait for an answer without a limit (brew install coreutils)" >&2
fi
git_net() { "${GIT_NET[@]}" "$@"; }
# 上限つきの命令の終了コードを理由の言葉にする
why_failed() {  # why_failed <終了コード> [上限の秒、 既定は git の上限]
    if timed_out "$1"; then echo "no answer in ${2:-${GIT_TIMEOUT}}s"; else echo "exit $1"; fi
}

# PR の先頭に検査を作る workflow の本数 (= 読めない時は空。 空は待つ側に数える)
listening_workflows() {
    [ "${workflows}" = "0" ] && { echo 0; return; }
    [ -n "${workflows}" ] && [ -n "${base}" ] || return
    local paths folder path file
    local -a files=()
    paths="$(gh_ api 'repos/{owner}/{repo}/contents/.github/workflows' -X GET -f ref="${base}" \
        -q '.[] | select(.name | test("\\.ya?ml$")) | .path')" || return
    folder="$(mktemp -d)"
    while IFS= read -r path; do
        [ -n "${path}" ] || continue
        file="${folder}/${#files[@]}.yml"
        gh_ api "repos/{owner}/{repo}/contents/${path}" -X GET -f ref="${base}" -H 'Accept: application/vnd.github.raw' \
            > "${file}" || rm -f "${file}"
        files+=("${file}")
    done <<< "${paths}"
    python3 "$(dirname "${BASH_SOURCE[0]}")/../lib/pr_workflows.py" --base "${base}" --head "${head_ref}" \
        ${files[@]+"${files[@]}"}
    rm -rf "${folder}"
}

# 検査を作る workflow が無い時: private は待たずに merge へ進み (= 0 を返す)、 公開の repo は止まる。 ほかは待ち続ける (= 1)
no_check_comes() {
    case "${visibility}" in
        PRIVATE) echo "pr-land: #${pr} is in a private repo with no workflow that runs on a pull request to ${base} or a push to ${head_ref}; its check is the task ci run before the merge, so nothing is awaited" ;;
        PUBLIC) stop "#${pr} is in a public repo with no workflow that runs on a pull request to ${base} or a push to ${head_ref}; a public repo is judged by its Actions (not merged)" ;;
        *) return 1 ;;
    esac
}

# 検査を待った秒が WAIT_BREAKDOWN_SEC を超えた時だけ、 一番長くかかった検査を 1 行言う (= 引数は待った秒。 秒を読めなくても merge は止めない)
say_longest_checks() {
    local checks longest
    [ "$1" -gt "${WAIT_BREAKDOWN_SEC}" ] || return 0
    checks="$(gh_ pr checks "${pr}" --json name,startedAt,completedAt)"
    if longest="$(printf '%s' "${checks}" | python3 "$(dirname "${BASH_SOURCE[0]}")/../lib/check_durations.py")"; then
        echo "pr-land: #${pr} the checks that took longest: ${longest}"
    else
        echo "pr-land: #${pr} the checks' own seconds could not be read"
    fi
}

# 1. 検査: PR の先頭に検査を作る workflow が在れば、 1 つ以上在って、 全部終わるまで待つ
visibility="$(repo_view --json visibility -q .visibility)"
[ -n "${visibility}" ] || why_unread="$(read_failure)"
# merge の確認から起こしまでの間に gh を呼ばないよう、 起こしと記録が使う repo の名前は検査を待つ前に読んでおく
slug="$(repo_view --json nameWithOwner -q .nameWithOwner)"
workflows="$(read_gh api 'repos/{owner}/{repo}/actions/workflows' -q .total_count)"
read -r pinned base head_ref <<< "$(read_gh pr view "${pr}" --json headRefOid,baseRefName,headRefName \
    -q '.headRefOid + " " + .baseRefName + " " + .headRefName')"
[ -n "${pinned}" ] || [ -n "${why_unread:-}" ] || why_unread="$(read_failure)"
if [ -n "${why_unread:-}" ]; then
    stop "gh could not read #${pr} or its repository in ${READ_TRIES} tries (not merged): ${why_unread}"
elif [ -z "${visibility}" ]; then
    stop "gh could not read the repository of #${pr} (not merged). The account it uses may not see this repository:
  run it with GH_TOKEN, or PR_LAND_GH, set to an account that can"
elif [ -z "${pinned}" ]; then
    # 検査を待つ前に確かめる: 無い番号では `gh pr checks` が空を返し続け、 上限まで「検査なし」 で待つ
    stop "this repository ($(repo_view --json nameWithOwner -q .nameWithOwner)) has no #${pr} (not merged).
  Run pr-land inside the repository the PR belongs to, or name it with --repo <owner/name> or the PR's URL"
elif [ -n "${named}" ] && [ "${named}" != "${pinned}" ]; then
    stop "the head of #${pr} is ${pinned:0:7}, not the named ${named:0:7} (not merged)"
fi
# 不具合の直し (= 題が fix) に、 前に決めた期待の変更を混ぜない。 本文と差分は題が fix の時だけ読む
check_expectations() {
    local title body diff unreadable="" why
    title="$(read_gh pr view "${pr}" --json title -q .title)"
    [ -n "${title}" ] || stop "gh could not read the title of #${pr} (not merged)"
    [[ "${title}" == fix* ]] || return 0
    body="$(read_gh pr view "${pr}" --json body -q .body)"
    diff="$(gh_ pr diff "${pr}")" || unreadable=1
    why="$(printf '%s\n' "${diff}" | PR_TITLE="${title}" PR_BODY="${body}" PR_DIFF_UNREADABLE="${unreadable}" \
        python3 "$(dirname "${BASH_SOURCE[0]}")/../lib/expectation_change.py")" && return 0
    stop "#${pr} ${why:-the expectations of its tests could not be judged} (not merged)"
}
check_expectations
# PR の先頭の commit に付いた workflow の run のうち、 まだ終わっていない数 (= 読めなければ 1 で返る)。 前の job の出力で後から
# 登録される job (matrix) は、 登録の前は検査に載らないが、 その run は全部の job が終わるまで completed にならない
runs_going() { ask_gh run list --commit "${pinned}" --json status -q '[.[] | select(.status != "completed")] | length'; }
# 固定した先頭の commit に付いた検査 (check run と commit の status) の数 (= 読めなければ 1 で返る)。 push の直後は、 GitHub が新しい
# 先頭の検査を登録する前に `gh pr checks` が前の先頭の結果を返すので、 先頭の sha の検査が 0 の間は通ったと読まない
head_runs() { ask_gh api "repos/{owner}/{repo}/commits/${pinned}/check-runs" -q .total_count; }
head_statuses() { ask_gh api "repos/{owner}/{repo}/commits/${pinned}/status" -q .total_count; }
checks_on_pinned() {    # head_runs と head_statuses の答えを足す (= 数が読めなければ何も出さない)
    local runs statuses
    runs="$(answer head_runs)"; statuses="$(answer head_statuses)"
    [[ "${runs}" =~ ^[0-9]+$ ]] || return 0
    [[ "${statuses}" =~ ^[0-9]+$ ]] || statuses=0
    echo $((runs + statuses))
}
# PR の今の先頭の sha (= 読めない時は空)
head_now() { gh_ pr view "${pr}" --json headRefOid -q .headRefOid || true; }
# 緑の後の問いは同時に訊く (= gh の 1 回は 1〜2 秒かかり、 順に訊くと merge がその足し算だけ遅れる)。 引数は問いの関数の名前
ask_at_once() {
    local one
    for one in "$@"; do
        (gh_err="${answers}/${one}.err"; : > "${gh_err}"; "${one}" > "${answers}/${one}"; echo "$?" > "${answers}/${one}.code") &
    done
    wait
}
answer() { cat "${answers}/$1" 2>/dev/null; }
# 問いが全部読めたか。 読めなかった物が在れば、 その gh の stderr を gh_err に置いて 1 で返る
were_read() {
    local one
    for one in "$@"; do
        [ "$(answer "${one}.code")" = 0 ] || { answer "${one}.err" > "${gh_err}"; return 1; }
    done
}
HEAD_ASKS=(head_runs head_statuses head_now)
# 今待っている先頭に付いた、 落ちたか打ち切られた検査の数 (= 読めなければ 1 で返る)。 追いつかせると GitHub は前の先頭の検査を
# 打ち切り、 `gh pr checks` はしばらくその結果を返すので、 先頭の sha で確かめてから落ちたと読む
failures_on_pinned() {
    local runs statuses
    runs="$(ask_gh api "repos/{owner}/{repo}/commits/${pinned}/check-runs" \
        -q '[.check_runs[] | select(.conclusion | IN("failure", "cancelled", "timed_out", "action_required", "startup_failure"))] | length')" || return 1
    statuses="$(ask_gh api "repos/{owner}/{repo}/commits/${pinned}/status" \
        -q '[.statuses[] | select(.state | IN("failure", "error"))] | length')" || return 1
    [ -z "${runs}${statuses}" ] || echo $((${runs:-0} + ${statuses:-0}))
}
stop_moved() {  # stop_moved <今の先頭の sha>
    stop "the head of #${pr} moved from ${pinned:0:7} to ${1:0:7} during the wait (not merged).
  Run pr-land again to await the checks of the new head"
}
# 待つ間に base が動いた PR を追いつかせる (= 冒頭の 1b)。 base が動き続けても必ず終わるよう、 回数に上限を置く
MAX_CATCH_UPS=2
catch_ups_left=0
own_head=""      # 最初に追いつかせる前の先頭 (= 追いつかせていなければ空)
head_since=0     # 今の先頭を待ち始めた時の waited
next_look=0
if [ -z "${named}${author}" ] && python3 "$(dirname "${BASH_SOURCE[0]}")/../lib/platform_tool.py" --root "${PLATFORM_ROOT}" \
        --repo "${slug##*/}" --base "${base}" --waits-for-ci >/dev/null 2>&1; then
    catch_ups_left="${MAX_CATCH_UPS}"
fi
look_interval() {   # base の動きを見る間隔の秒 (= 1 回で gh を 1〜2 回呼ぶので、 検査の見回りより空ける)
    if [ -n "${PR_LAND_INTERVAL:-}" ]; then echo "${PR_LAND_INTERVAL}"
    elif [ "${waited}" -lt "${EARLY_SEC}" ]; then echo 15
    elif [ "${waited}" -lt "${MID_SEC}" ]; then echo 30
    else echo 120; fi
}
look_at_base() {
    local said new_head
    said="$(python3 "$(dirname "${BASH_SOURCE[0]}")/../lib/pr_catch_up.py" --pr "${pr}" --base "${base}" --head "${pinned}" -- "${GH[@]}")"
    case "${said}" in
        "caught-up "*)
            new_head="${said#caught-up }"
            echo "pr-land: #${pr} ${base} moved during the wait, so it was merged into the PR (${pinned:0:7} -> ${new_head:0:7}); awaiting the checks of the new head"
            own_head="${own_head:-${pinned}}"; pinned="${new_head}"
            catch_ups_left=$((catch_ups_left - 1)); skipped_looks=0
            head_since="${waited}"; wait_until=$((waited + TIMEOUT)) ;;
        "refused "*)
            catch_ups_left=0
            echo "pr-land: #${pr} ${base} moved during the wait and could not be merged into the PR (${said#refused }); awaiting the checks it has" ;;
        moved) stop_moved "$(head_now)" ;;
    esac
    next_look=$((waited + $(look_interval)))
}
# run が 1 本も来ない・PR の側の run が来ない、と読むまでの秒
RUNS_REGISTER_SEC=60
# PR の先頭の run の姿 (= some: 走っている物か、 飛ばされたのではない物が在る・1 本も無い / pull: 全部が飛ばされて終わり、 PR の側の run が在る /
# push: 全部が飛ばされて終わり、 PR の側の run はまだ無い)
SKIPPED_RUNS='if length == 0 or any(.[]; .status != "completed" or .conclusion != "skipped") then "some"
    elif any(.[]; .event == "pull_request") then "pull" else "push" end'
# 先頭の run が全部飛ばされて終わっているか。 PR の側の run は push の側より 10 秒ほど後に載るので、 それが載るまでは「全部」 と読まない
# (= push の側だけの workflow の repo は、 RUNS_REGISTER_SEC 待っても載らない時に読む)。 引数はこれまで待った秒
every_run_skipped() {
    local seen
    seen="$(ask_gh run list --commit "${pinned}" --json status,conclusion,event -q "${SKIPPED_RUNS}")" || return 1
    [ "${seen}" = pull ] || { [ "${seen}" = push ] && [ "$1" -ge "${RUNS_REGISTER_SEC}" ]; }
}
# private の repo で、 全部が飛ばされたと続けて何回読めば、 走る検査は来ないとするか (= 同じ時に載る別の workflow が 1 回目の見の直後に出る隙を塞ぐ)
SKIPPED_LOOKS=2
skipped_looks=0
# 検査が全部通り、 run の片付けだけが残る間は、 最初の QUICK_ROUNDS 回を 1 秒おきに見る (= run は最後の検査の数秒後に終わる)
QUICK_ROUNDS=4
runs_left=""
listening=""
counted=0
waiting=1
if [ "${workflows}" = "0" ]; then
    listening=0
    counted=1
    no_check_comes && waiting=0
fi
waited=0
wait_until="${TIMEOUT}"   # 待ちを切る時の waited (= 追いつかせた時は、 新しい検査のために延ばす)
wait_started="$(now_sec)"
checks_wait_sec=""
passed_at=""     # 緑を読んだ時刻 (= 緑から merge までの秒を、 見つけるまでと頼んでからに分けるため。 検査を待たない merge では空)
elapsed_sec() { echo $(($(now_sec) - wait_started)); }
skipped_only=""
unread_said=""
now=""
while [ "${waiting}" = 1 ]; do
    verdict="$(gh_read pr checks "${pr}" --json name,bucket | python3 -c '
import json, sys
try:
    checks = json.load(sys.stdin)
except ValueError:
    print("unread"); sys.exit()
buckets = [c.get("bucket") for c in checks]
bad = [c.get("name", "?") for c in checks if c.get("bucket") in ("fail", "cancel")]
if bad:
    print("fail " + ", ".join(bad))
elif not buckets:
    print("none")
elif "pending" in buckets:
    print("pending")
elif "pass" not in buckets:
    print("skipped")
else:
    print("pass %d" % len(buckets))
')"
    # 答えが JSON でないのは、 検査がまだ無い時 (= gh はそう言って落ちる) か、 読めなかった時
    if [ "${verdict}" = unread ] && { ! grep -v 'direnv: ' "${gh_err}" | grep -q '[^[:space:]]' || grep -q "no checks reported" "${gh_err}"; }; then
        verdict="none"
    fi
    # 飛ばした検査だけなら、 走る検査はまだ登録されていない (= push の側の workflow が先に飛ばした物だけを載せる)
    skipped_only=""
    [ "${verdict}" = skipped ] && { skipped_only=1; verdict="pending"; }
    # private の repo では、 workflow が自分を飛ばすと、 走る検査は待っても来ない (= 公開の repo は Actions の結果で判定するので待つ)
    if [ -n "${skipped_only}" ] && [ "${visibility}" = PRIVATE ] && every_run_skipped "$((waited - head_since))"; then
        skipped_looks=$((skipped_looks + 1))
        if [ "${skipped_looks}" -ge "${SKIPPED_LOOKS}" ]; then
            echo "pr-land: #${pr} no check ran: this private repo skips every workflow run on its head; its check is the task ci run before the merge"
            break
        fi
    else
        skipped_looks=0
    fi
    case "${verdict}" in
        pass*)
            # 載っている検査が全部通っても、 run が走っていれば後から検査が足される (= 読む権限が無い時は検査だけで決める)
            # 載っている検査が前の先頭の物なら、 先頭の sha にはまだ検査が無い (= 読む権限が無い時は今までどおり検査で決める)
            # run が残っていると分かった後は run だけを訊き、 終わってから残りを訊く (= 待つ間の gh の回数を増やさない)
            if [ -n "${runs_left}" ]; then ask_at_once runs_going; else ask_at_once runs_going "${HEAD_ASKS[@]}"; fi
            going="$(answer runs_going)"
            if were_read runs_going && [ "${going:-0}" = "0" ] && [ -n "${runs_left}" ]; then
                runs_left=""; ask_at_once "${HEAD_ASKS[@]}"
            fi
            if ! were_read runs_going; then verdict="unread"
            elif [ "${going:-0}" != "0" ]; then verdict="pending"; runs_left=1
            elif ! were_read head_runs head_statuses; then verdict="unread"
            else
                on_head="$(checks_on_pinned)"
                if [ "${on_head:-1}" = "0" ]; then verdict="pending"
                else
                    checks_wait_sec="$(elapsed_sec)"; passed_at="$(date -u +%Y-%m-%dT%H:%M:%SZ)"
                    now="$(answer head_now)"
                    echo "pr-land: #${pr} checks passed (${verdict#pass }) after ${checks_wait_sec}s"; break
                fi
            fi ;;
        fail*)
            failed=1
            if [ -n "${own_head}" ] && ! failed="$(failures_on_pinned)"; then verdict="unread"
            elif [ "${failed:-1}" = 0 ]; then verdict="pending"
            else stop "a check failed on #${pr}: ${verdict#fail } after $(elapsed_sec)s (not merged)"; fi ;;
    esac
    # 読めない token は待っても読めない (= 「検査なし」 として上限まで待たない)
    if [ "${verdict}" = unread ] && grep -q "Resource not accessible" "${gh_err}"; then
        stop "gh could not read the checks of #${pr} (not merged): this account's token may not read them.
  Run it with PR_LAND_GH (e.g. PR_LAND_GH=gh with GH_TOKEN) set to an account that can"
    fi
    if [ "${verdict}" = unread ] && [ -z "${unread_said}" ]; then
        unread_said=1
        echo "pr-land: gh could not read the checks of #${pr} ($(last_error_line "$(cat "${gh_err}")")); asking again" >&2
    fi
    # 検査がまだ 1 本も載っていない時だけ、 来るかを数える (= 1 回だけ。 載っていれば数えずに待つ)
    if [ "${verdict}" = "none" ] && [ "${counted}" = 0 ]; then
        counted=1
        listening="$(listening_workflows)"
        [ "${listening}" = "0" ] && no_check_comes && break
    fi
    if [ "${waited}" -ge "${wait_until}" ]; then
        [ "${verdict}" = unread ] && stop "gh could not read the checks of #${pr} in ${TIMEOUT}s (not merged): $(last_error_line "$(cat "${gh_err}")")"
        [ -n "${skipped_only}" ] && stop "only skipped checks were reported on #${pr} in ${TIMEOUT}s, and none that ran (not merged)"
        # 衝突のある PR には GitHub が pull_request の run を立てない (= Actions の切り替えでは直らない)
        if [ "${verdict}" = "none" ] && [ "$(gh_ pr view "${pr}" --json mergeStateStatus -q .mergeStateStatus)" = "DIRTY" ]; then
            stop "no check was ever reported on #${pr} in ${TIMEOUT}s (not merged): the PR conflicts with its base,
  and GitHub starts no pull_request run for a conflicting PR. Merge the base into the branch, resolve, push again"
        fi
        heard="${listening} workflow(s) on ${base} run on a pull request to it or a push to ${head_ref}"
        [ -n "${listening}" ] || heard="a workflow here may run on a pull request"
        [ "${verdict}" = "none" ] && stop "no check was ever reported on #${pr} in ${TIMEOUT}s (not merged).
  If the PR has no conflict, ${heard}, and GitHub created no run for this PR at all, GitHub's
  record of which workflow starts on which event is stale for this repository: turn the repository's
  Actions off and on again ('gh api -X PUT repos/{owner}/{repo}/actions/permissions -F enabled=false',
  then the same with '-F enabled=true' and the allowed_actions it had), then push to the PR again"
        stop "the checks on #${pr} did not finish in ${TIMEOUT}s (not merged)"
    fi
    # 検査が全部通って run の片付けだけが残る時は、 もう緑なので見ない
    if [ "${catch_ups_left}" -gt 0 ] && [ -z "${runs_left}" ] && [ "${waited}" -ge "${next_look}" ]; then look_at_base; fi
    pause="$(pause_sec "${waited}" "${verdict}" "$([ -n "${runs_left}" ] || { [ -n "${skipped_only}" ] && [ "${visibility}" = PRIVATE ]; } && echo 2 || echo 1)")"
    if [ -n "${runs_left}" ] && [ "${verdict}" = pending ] && [ "${QUICK_ROUNDS}" -gt 0 ] && [ -z "${PR_LAND_INTERVAL:-}" ]; then
        pause=1; QUICK_ROUNDS=$((QUICK_ROUNDS - 1))
    fi
    sleep "${pause}"
    waited=$((waited + pause + 1))
done

[ -n "${checks_wait_sec}" ] || checks_wait_sec="$(elapsed_sec)"

# 2. merge して、 merge されたのを読んで確かめる
read_state() {
    local landed
    landed="$(read_gh pr view "${pr}" --json state,baseRefName,mergeCommit,headRefName,headRefOid -q '.state + " " + .baseRefName + " " + (.mergeCommit.oid // "-") + " " + .headRefOid + " " + .headRefName')"
    read -r state base commit head_at head <<< "${landed}"
    [ "${commit:-}" = "-" ] && commit=""
}
[ -n "${now}" ] || now="$(head_now)"     # 検査を待たずに来た時と、 緑の後に読めなかった時
[ "${now}" = "${pinned}" ] || stop_moved "${now}"
# 元の branch は、 どちらの口でも merge の後に remove_merged_branch が消す
if [ -n "${author}" ]; then   # REST の merge は author を決められない
    merge_args=(pr merge "${pr}" "${how}" --match-head-commit "${pinned}" --author-email "${author}")
    [ -n "${subject}" ] && merge_args+=(--subject "${subject}")
    [ -n "${body_file}" ] && merge_args+=(--body-file "${body_file}")
else
    merge_args=(api -X PUT "repos/{owner}/{repo}/pulls/${pr}/merge" -f merge_method="${how#--}" -f sha="${pinned}")
    [ -n "${subject}" ] && merge_args+=(-f commit_title="${subject}")
    [ -n "${body_file}" ] && merge_args+=(-F commit_message="@${body_file}")
fi
# 答えの来なかった頼みは、 GitHub の側で後から入ることが在るので、 状態に出るまでこの回数だけ読む
LATE_MERGE_LOOKS=10
merge_err="$(gh_within "${MERGE_TIMEOUT}" "${merge_args[@]}" 2>&1 >/dev/null)"; merge_code=$?
read_state
if timed_out "${merge_code}"; then
    merge_err="no answer from gh in ${MERGE_TIMEOUT}s; GitHub may still merge it"
    for ((look = 1; look < LATE_MERGE_LOOKS; look++)); do
        [ "${state:-}" = "MERGED" ] && break
        sleep "${PR_LAND_INTERVAL:-${EARLY_INTERVAL}}"
        read_state
    done
fi
if [ "${state:-}" != "MERGED" ]; then
    said="$(last_error_line "${merge_err}")"
    reason="a conflict, or a rule of the branch"
    [ -n "${said}" ] && reason="gh: ${said#gh: }"
    stop "#${pr} is ${state:-unreadable} after the merge was asked for (${reason}); nothing was tagged"
fi
echo "pr-land: #${pr} merged into ${base} (${commit:0:7})"

# 取り込みを起こす命令を 1 回打つ (= 起こせたら 0。 落ちたら、 理由を 1 行だけ出して 1)
run_kick() {
    local said
    said="$("${KICK[@]}" 2>&1)" && return 0
    said="$(last_error_line "${said}")"
    echo "${KICK[0]} failed${said:+ (${said})}"
    return 1
}

# 取り込みを起こす前に、 器の更新へ 「走っている最中なら終わりにもう 1 回」 を頼む印を置く (= 無ければ作り、 在れば mtime を今にする。
# 走っている最中の kickstart は何もしないので、 その回が merge より前に fetch を済ませていると、 印が無ければ次の定期まで遅れる)。
# 置けなくても起こしは打つので、 理由を 1 行言うだけにする。 `$(...)` の中の run_kick では言葉が消えるので、 呼ぶ側が置く
place_rerun_mark() {
    local mark="${PLATFORM_ROOT}/${RERUN_MARK_FILE}" said
    if ! said="$(mkdir -p "$(dirname "${mark}")" 2>&1 && touch "${mark}" 2>&1)"; then
        echo "pr-land: rerun mark not placed: $(last_error_line "${said}")"
    fi
}

# もう 1 台の機械の名前 (= 器の `config/claude-pwa-client/config.json` の `agent_message_peers` の鍵。 1 行に 1 つ)。 読めない時は 1 で、 理由を 1 行出す
peer_names() {
    local config="${PLATFORM_ROOT}/config/claude-pwa-client/config.json"
    [ -f "${config}" ] || { echo "${config} does not exist on this machine"; return 1; }
    python3 -c 'import json, sys
try:
    peers = json.load(open(sys.argv[1])).get("agent_message_peers", {})
except (OSError, ValueError, AttributeError):
    print(sys.argv[1] + " is unreadable"); sys.exit(1)
if not isinstance(peers, dict) or not peers:
    print("no peer is configured in " + sys.argv[1]); sys.exit(1)
print("\n".join(peers))' "${config}"
}

# 相手 1 台の取り込みを起こす (= 起こせたら 0。 落ちたら、 理由を 1 行だけ出して 1)
run_peer_kick() {
    local said
    said="$("${PEER_KICK[@]}" "$1" 2>&1)" && return 0
    said="$(last_error_line "${said}")"
    echo "${said:-${PEER_KICK[0]} failed}"
    return 1
}

# 相手の機械の取り込みを 1 台ずつ起こす (= 起こせた名前を PEERS_KICKED に足す)
PEERS_KICKED=()
kick_peers() {
    local names name why
    if ! names="$(peer_names)"; then
        echo "pr-land: peer update not kicked: ${names}"; return
    fi
    while IFS= read -r name; do
        [ -n "${name}" ] || continue
        if why="$(run_peer_kick "${name}")"; then
            echo "pr-land: kicked the platform update on ${name}"; PEERS_KICKED+=("${name}")
        else
            echo "pr-land: peer update not kicked: ${name}: ${why}"
        fi
    done <<< "${names}"
}

# 最初に起こせた相手へ、 merge の commit の run が済んだ後にもう 1 回起こす
kick_peers_again() {
    local name why short="${commit:0:7}"
    for name in ${PEERS_KICKED[@]+"${PEERS_KICKED[@]}"}; do
        if why="$(run_peer_kick "${name}")"; then
            echo "pr-land: kicked the platform update on ${name} again after the checks of ${short}"
        else
            echo "pr-land: peer update not kicked again: ${name}: ${why}"
        fi
    done
}

# commit に付いた Actions の run の今の姿を 1 語で言う (= none: 1 本も無い・読めない / pending: 終わっていない run が在る /
# fail: 全部終わって、 緑でも skipped でも neutral でも cancelled でもない run が在る /
# cancelled: 全部終わって、 赤は無く、 打ち切られた run が在る (= 後の merge が前の run を打ち切る設定で起きる) / pass: 全部終わって緑)
COMMIT_RUNS_VERDICT='if length == 0 then "none"
    elif any(.[]; .status != "completed") then "pending"
    elif any(.[]; (.conclusion | IN("success", "skipped", "neutral", "cancelled")) | not) then "fail"
    elif any(.[]; .conclusion == "cancelled") then "cancelled"
    else "pass" end'

# merge の commit の run が全部終わるまで待ち、 結果を pass・fail・cancelled・none・unread・timeout の 1 語で出す (= 待つ上限は TIMEOUT。
# run が 1 本も来ないまま RUNS_REGISTER_SEC (= TIMEOUT が短ければそれ) 経てば none)
await_commit_runs() {
    local sha="$1" waited=0 verdict pause register="${RUNS_REGISTER_SEC}"
    [ "${TIMEOUT}" -lt "${register}" ] && register="${TIMEOUT}"
    while :; do
        verdict="$(ask_gh run list --commit "${sha}" --json status,conclusion -q "${COMMIT_RUNS_VERDICT}")" || verdict="unread"
        verdict="${verdict:-none}"
        case "${verdict}" in
            pass|fail|cancelled) echo "${verdict}"; return ;;
            none) [ "${waited}" -ge "${register}" ] && { echo none; return; } ;;
        esac
        [ "${waited}" -ge "${TIMEOUT}" ] && { [ "${verdict}" = unread ] && echo unread || echo timeout; return; }
        pause="$(pause_sec "${waited}" "${verdict}")"
        sleep "${pause}"
        waited=$((waited + pause + 1))
    done
}

# 最初の起こしの後、 merge の commit の木が PR の先頭の木と違う時だけ、 その commit の run が済んでからもう 1 回起こす
kick_again_after_checks() {
    local merge_tree head_tree short="${commit:0:7}" why began verdict runs_wait_sec
    local not_kicked="pr-land: platform update not kicked again:"
    [ -n "${commit:-}" ] || { echo "${not_kicked} #${pr} names no merge commit"; return; }
    merge_tree="$(gh_ api "repos/{owner}/{repo}/commits/${commit}" -q .commit.tree.sha)"
    head_tree="$(gh_ api "repos/{owner}/{repo}/commits/${head_at}" -q .commit.tree.sha)"
    if [ -z "${merge_tree}" ] || [ -z "${head_tree}" ]; then
        echo "${not_kicked} could not read the trees of ${short} and of the head ${head_at:0:7}"; return
    fi
    [ "${merge_tree}" = "${head_tree}" ] && return
    began="$(now_sec)"
    verdict="$(await_commit_runs "${commit}")"
    runs_wait_sec=$(($(now_sec) - began))
    [ "${runs_wait_sec}" -gt "${WAIT_BREAKDOWN_SEC}" ] && echo "pr-land: waited ${runs_wait_sec}s for the runs on ${short}"
    case "${verdict}" in
        pass)
            if [ "${local_kicked}" = 1 ]; then
                place_rerun_mark
                if why="$(run_kick)"; then echo "pr-land: kicked the platform update again after the checks of ${short}"
                else echo "${not_kicked} ${why}"; fi
            fi
            kick_peers_again ;;
        fail) echo "${not_kicked} a run on ${short} did not pass" ;;
        cancelled) echo "${not_kicked} the runs on ${short} were cancelled before they finished, and none is red (a later merge may have taken their place)" ;;
        none) echo "${not_kicked} no run was reported on ${short}" ;;
        unread) echo "${not_kicked} gh could not read the runs on ${short} in ${TIMEOUT}s" ;;
        *) echo "${not_kicked} the runs on ${short} did not finish in ${TIMEOUT}s" ;;
    esac
}

# 器の道具へ merge した時だけ、 この機械の取り込みと、 もう 1 台の取り込みを 1 回すぐ起こす (= 1 回目) (= merge を止めない。 起こせない理由は 1 行言う)
local_kicked=0
kick_platform_update() {
    local tool why
    if ! tool="$(python3 "$(dirname "${BASH_SOURCE[0]}")/../lib/platform_tool.py" --root "${PLATFORM_ROOT}" --repo "${slug##*/}" --base "${base}")"; then
        echo "pr-land: platform update not kicked: ${tool:-the platform tools could not be read}"; return
    fi
    if [ -z "${PR_LAND_KICK:-}" ] && [ ! -f "${UPDATE_PLIST}" ]; then
        echo "pr-land: platform update not kicked: ${UPDATE_PLIST} does not exist on this machine"
    else
        place_rerun_mark
        if ! why="$(run_kick)"; then
            echo "pr-land: platform update not kicked: ${why}"
        else
            echo "pr-land: kicked the platform update for ${tool}"; local_kicked=1
        fi
    fi
    kick_peers
}

# 2 回目の起こし: 1 回目で 1 台でも起こせた時だけ
kick_again_when_kicked() {
    if [ "${local_kicked}" = 1 ] || [ "${#PEERS_KICKED[@]}" -gt 0 ]; then kick_again_after_checks; fi
}

# 残っている元の branch は、 PR の先頭と同じ commit を指している時だけ消す (= 後から積まれた物は残す)
remove_merged_branch() {
    local left code limit="${GIT_TIMEOUT}"
    [ "${keep}" -eq 0 ] && [ -n "${head:-}" ] || return 0
    if [ -n "${repo}" ]; then   # 今いる folder の clone は別の repo なので、 API で読んで消す
        limit="${GH_TIMEOUT}"
        left="$(gh_ api "repos/{owner}/{repo}/git/ref/heads/${head}" -q .object.sha)"
        removed() { gh_ api -X DELETE "repos/{owner}/{repo}/git/refs/heads/${head}"; }
    else
        left="$(git_net ls-remote --heads origin "refs/heads/${head}" 2>/dev/null)"; code=$?
        if [ "${code}" -ne 0 ]; then
            echo "pr-land: could not ask origin for the merged branch ${head} ($(why_failed "${code}")); it may still be there"; return 0
        fi
        left="${left%%[[:space:]]*}"
        removed() { git_net push -q origin --delete "${head}" 2>/dev/null; }
    fi
    if [ -n "${left}" ] && [ "${left}" = "${head_at}" ]; then
        removed; code=$?
        if [ "${code}" -eq 0 ]; then echo "pr-land: removed the merged branch ${head} from origin"
        else echo "pr-land: could not remove the merged branch ${head} from origin ($(why_failed "${code}" "${limit}"))"; fi
    elif [ -n "${left}" ]; then
        echo "pr-land: ${head} is still on origin and has moved since the PR (left alone)"
    fi
}

# merge の記録 (= merge を止めない。 理由は merge_full_run.py が stderr に言う。 全部の試験は起こさない)
record_merge() {
    gh_ pr view "${pr}" --json mergedAt,commits \
        | python3 "$(dirname "${BASH_SOURCE[0]}")/merge_full_run.py" after-merge --pr "${pr}" --commit "${commit:-}" \
            --repo "${slug}" --checks-wait-sec "${checks_wait_sec}" ${passed_at:+--passed-at "${passed_at}"} ${own_head:+--own-head "${own_head}"}
}

# 起こしは merge を確かめた行の直後に打ち、 branch の掃除と merge の記録は起こしの後に回す (= 起こしは、 それらの結果を使わない)。
# 2 回目の起こしは run を待つので、 掃除と記録の後
kick_platform_update
remove_merged_branch
record_merge
say_longest_checks "${checks_wait_sec}"     # 言うだけなので、 merge を待たせない所で訊く
kick_again_when_kicked

# 3. tag は、 merge された commit にだけ打つ
if [ -n "${tag}" ]; then
    [ -n "${commit:-}" ] || stop "#${pr} is merged but names no merge commit; ${tag} was not placed"
    git_net fetch -q origin "${base}" || stop "could not fetch ${base} ($(why_failed "$?")); ${tag} was not placed"
    git cat-file -e "${commit}^{commit}" 2>/dev/null || stop "the merge commit ${commit:0:7} is not here after the fetch; ${tag} was not placed"
    git tag "${tag}" "${commit}" || stop "could not place ${tag}"
    git_net push -q origin "${tag}" || stop "${tag} is placed here but was not pushed ($(why_failed "$?"))"
    echo "pr-land: ${tag} placed on ${commit:0:7} and pushed"
fi
}
main "$@"; exit
