"""client の `tabs` の path を返す口 (= 呼び手は全部ここを通す。 shell からは `python3 lib/client_tabs.py` が path を 1 行出す)。

macOS には client と関係の無い `/usr/bin/tabs` (端末のタブ幅の命令) が在るので、 PATH に `tabs` が在るだけでは client の中と決められない。
PATH を前から見て、 OS の folder (`OS_FOLDERS`) の外に在る最初の実行できる `tabs` を client の物とする。 無ければ None (= shell では
何も出さずに終了コード 1)。 呼び手ごとに命令を差し替える環境変数 (試験が作り物を渡すため) の名前を渡すと、 その値 (絶対 path か名前) を
そのまま使い、 OS の folder の見分けはしない。 試験は tests/test-client-tabs.sh。

`tabs_items` は `tabs … --json` を 1 回打って行の並びを返し、 読めなかった時は理由 (時間切れ・終了コード・読めない答え) を返す
(呼ぶのは startup/deck_lines.py と lib/operator_deck.py。 試験は tests/test-deck-lines.sh)。
"""

from __future__ import annotations

import json
import os
import shutil
import subprocess
import sys
from collections.abc import Iterable, Sequence

COMMAND_NAME = "tabs"
#: client の `tabs` ではない同名の命令が入る、 OS の folder
OS_FOLDERS: tuple[str, ...] = ("/usr/bin", "/bin", "/usr/sbin", "/sbin")
#: 理由に添える、 命令の言葉の長さの上限 (= 1 行に収める)
SAID_LIMIT = 80


def client_tabs(replacing_env: str | None = None, *, search_path: str | None = None,
                os_folders: Iterable[str] = OS_FOLDERS) -> str | None:
    """client の `tabs` の path。 無ければ None。 `replacing_env` の環境変数に値が在れば、 その値が指す実行できる物。"""
    replaced = os.environ.get(replacing_env) if replacing_env else None
    if replaced:
        return shutil.which(replaced)
    skipped = {os.path.realpath(folder) for folder in os_folders}
    path = os.environ.get("PATH", os.defpath) if search_path is None else search_path
    for folder in path.split(os.pathsep):
        if not folder or os.path.realpath(folder) in skipped:
            continue
        candidate = os.path.join(folder, COMMAND_NAME)
        if os.path.isfile(candidate) and os.access(candidate, os.X_OK):
            return candidate
    return None


def tabs_items(tabs: str, words: Sequence[str], *, timeout_s: float) -> tuple[list[dict], str | None]:
    """`tabs <words>` の答えの行の並びと、 読めなかった理由。 読めた時の理由は None、 読めなかった時の並びは空。"""
    try:
        done = subprocess.run([tabs, *words], capture_output=True, text=True, timeout=timeout_s, check=False)
    except subprocess.TimeoutExpired:
        return [], f"no answer from tabs in {timeout_s:g} s"
    except OSError as error:
        return [], f"tabs could not be run: {error.strerror}"
    said = " ".join((done.stderr or done.stdout).split())[:SAID_LIMIT]
    if done.returncode != 0:
        return [], f"tabs ended with {done.returncode}: {said}"
    try:
        return list(json.loads(done.stdout)["items"]), None
    except (ValueError, KeyError, TypeError):
        return [], f"not read: {said}"


def main() -> int:
    found = client_tabs()
    if found is None:
        return 1
    print(found)
    return 0


if __name__ == "__main__":
    sys.exit(main())
