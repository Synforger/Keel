#!/usr/bin/env python3
"""検査を待つ PR が、 待つ間に動いた base に置いて行かれていたら、 GitHub に追いつかせる。

呼ぶのは `work/pr-land.sh` (= 検査が緑になる前の見回りの間)。 base が動いた後の PR は、 そのまま緑になって merge されても、
検査が見た木と merge の木が違うので、 器の取り込みは base の検査をもう 1 回待つ。 待つ間に追いつかせれば、 新しい検査 1 回で済む。
緑になった後は、 追いつかせても merge してからの検査と同じ長さを待つので、 呼ばない。

追いつかせるのは、 次の 2 つが揃う時だけ (= 器の取り込みが「base の最後の動きより後の検査」を緑と認める線と同じ)。
- PR の先頭が base の先頭を含まない
- 先頭に付いた検査の組 (check suite) に、 base の先頭の commit より前に作られた物が在る

  python3 .tooling/lib/pr_catch_up.py --pr <番号> --base <branch> --head <待っている先頭の sha> -- <gh の命令...>

標準出力の 1 行が答え (= 終了コードはいつも 0。 読めなくても、 待ちは今までどおり続けられる)。
  current           追いつかせなくてよい
  caught-up <sha>   追いつかせた。 <sha> は新しい先頭 (= 前の先頭と base だけを親に持つと確かめた物)
  refused <理由>    追いつかせられない (= 衝突・fork・GitHub が断った)。 もう訊かなくてよい
  unread <理由>     GitHub が答えなかった。 次の見回りで訊き直す
  moved             頼んだ後の先頭が、 前の先頭と base の merge ではない (= 外から動いた)

repo は gh の `{owner}/{repo}` に任せる (= 今いる folder か GH_REPO)。 試験は tests/test-pr-land-catch-up.sh。
"""

from __future__ import annotations

import argparse
import json
import subprocess
import sys
import time

REPO = "repos/{owner}/{repo}"
GH_TIMEOUT_S = 60
# 頼んだ後に新しい先頭が見えるまで待つ回数と間隔 (= GitHub は受け付けてから数秒で branch を進める)
HEAD_LOOKS = 30
HEAD_LOOK_INTERVAL_S = 1.0


class Unread(Exception):
    """GitHub の答えを読めなかった。 理由を 1 行持つ。"""


class GitHub:
    """gh の命令 1 つを通して、 今の repo の API を読み書きする口。"""

    def __init__(self, command: list[str]) -> None:
        self._command = command

    def ask(self, path: str, query: str, *options: str) -> object:
        """`path` の答えに jq の `query` を当てた JSON。 読めなければ Unread。"""
        try:
            done = subprocess.run([*self._command, "api", f"{REPO}/{path}", *options, "-q", query],
                                  capture_output=True, text=True, timeout=GH_TIMEOUT_S)
        except (OSError, subprocess.TimeoutExpired) as error:
            raise Unread(type(error).__name__) from error
        if done.returncode != 0:
            raise Unread(_last_line(done.stderr) or f"gh exited {done.returncode}")
        try:
            return json.loads(done.stdout)
        except ValueError as error:
            raise Unread(f"gh answered no JSON for {path}") from error


def _last_line(text: str) -> str:
    """gh の stderr の最後の 1 行 (= direnv が出す読み込みの行は除く)。"""
    lines = [line.strip() for line in text.splitlines() if line.strip() and "direnv: " not in line]
    return lines[-1] if lines else ""


def is_left_behind(behind_count: int, base_moved_at: str, suite_times: list[str]) -> bool:
    """PR の先頭が base の先頭を含まず、 検査の組のどれかが base の最後の動きより後に作られていないか。

    時刻はどちらも GitHub の UTC の書き方 (`2026-12-20T18:51:56Z`) なので、 文字の順が時刻の順になる。 検査がまだ 1 つも
    無ければ、 これから作られる検査が今の base を見るので、 置いて行かれていない。"""
    return behind_count > 0 and bool(suite_times) and min(suite_times) <= base_moved_at


def look(github: GitHub, base: str, head: str) -> bool:
    """今の base に対して、 `head` が置いて行かれているか。"""
    base_now = github.ask(f"compare/{base}...{head}", "{behind: .behind_by, moved_at: .base_commit.commit.committer.date}")
    if not base_now["behind"]:
        return False
    suites = github.ask(f"commits/{head}/check-suites", "[.check_suites[] | select(.latest_check_runs_count > 0) | .created_at]")
    return is_left_behind(base_now["behind"], base_now["moved_at"], suites)


def catch_up(github: GitHub, pr: str, base: str, head: str) -> str:
    """置いて行かれた PR を追いつかせ、 答えの 1 行を返す。"""
    if not github.ask(f"pulls/{pr}", ".head.repo.full_name == .base.repo.full_name"):
        return "refused its branch is in a fork"
    try:
        github.ask(f"pulls/{pr}/update-branch", ".", "-X", "PUT", "-f", f"expected_head_sha={head}")
    except Unread as refusal:
        return f"refused {refusal}"
    new_head = head
    for _ in range(HEAD_LOOKS):
        new_head = github.ask(f"pulls/{pr}", "{sha: .head.sha}")["sha"]
        if new_head != head:
            break
        time.sleep(HEAD_LOOK_INTERVAL_S)
    else:
        return "refused GitHub took the request but the branch did not move"
    parents = github.ask(f"commits/{new_head}", "[.parents[].sha]")
    if len(parents) != 2 or parents[0] != head:
        return "moved"
    ahead_of_base = github.ask(f"compare/{base}...{parents[1]}", "{ahead: .ahead_by}")["ahead"]
    return "moved" if ahead_of_base else f"caught-up {new_head}"


def main(argv: list[str]) -> int:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--pr", required=True)
    parser.add_argument("--base", required=True)
    parser.add_argument("--head", required=True)
    parser.add_argument("gh", nargs="+")
    arguments = parser.parse_args(argv)
    github = GitHub(arguments.gh)
    try:
        if look(github, arguments.base, arguments.head):
            print(catch_up(github, arguments.pr, arguments.base, arguments.head))
        else:
            print("current")
    except (Unread, KeyError, TypeError) as error:
        print(f"unread {error}")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
