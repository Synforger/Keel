#!/usr/bin/env python3
"""フォークのタブが、 締めの最後に自分のタブを閉じる入口。 呼ぶのは skill session-end の「フォークを閉じる時」。

  python3 .tooling/session-end/close_fork_tab.py [--check]

client の記録でフォーク (= `parent_id` を持ち、 子でないタブ) と分かり、 走っている子が無い時だけ、 画面の ⋯ の「閉じる」と同じ口を打つ。
どちらかが違えば何も閉じず、 理由を 1 行出して 1 で終わる。 `--check` は確かめだけをして、 元のタブの id を出す。
"""

from __future__ import annotations

import argparse
import json
import os
import sys
import urllib.error
import urllib.request
from pathlib import Path

TABS_PARTS = ("state", "claude-pwa-client", "data", "session_meta.json")
DEFAULT_PORT = "8765"
#: 閉じる口は、 中の会話が終わるのを待ってから答える
TIMEOUT_S = 60


def load_tabs() -> list[dict]:
    """client のタブの記録。 読めなければ空。"""
    root = Path(os.environ.get("AGENT_PLATFORM_ROOT") or Path.home() / "agent-platform")
    try:
        found = json.loads(root.joinpath(*TABS_PARTS).read_text(encoding="utf-8"))
    except (OSError, ValueError):
        return []
    return [tab for tab in found if isinstance(tab, dict)] if isinstance(found, list) else []


def refusal(tabs: list[dict], me: str) -> str:
    """閉じてはいけない理由。 閉じてよければ空。"""
    mine = next((tab for tab in tabs if tab.get("id") == me), None) if me else None
    if mine is None:
        return "このタブが client の記録に無い"
    if mine.get("child") or not mine.get("parent_id"):
        return "このタブはフォークではない。 タブは残す"
    children = [str(tab.get("id")) for tab in tabs if tab.get("child") and tab.get("parent_id") == me]
    if children:
        return f"子のタブが残っている ({' '.join(children)})。 報告を受け取って閉じてから打ち直す"
    return ""


def close_tab(me: str) -> str:
    """自分のタブを閉じる。 失敗した理由を返し、 閉じたら空。"""
    request = urllib.request.Request(f"http://127.0.0.1:{os.environ.get('PWA_PORT') or DEFAULT_PORT}/sessions/{me}", method="DELETE")
    try:
        with urllib.request.urlopen(request, timeout=TIMEOUT_S):
            return ""
    except (urllib.error.URLError, OSError) as error:
        return f"client が閉じなかった ({error})"


def main() -> int:
    parser = argparse.ArgumentParser(description="Close this tab at the end of its session, when it is a fork.")
    parser.add_argument("--check", action="store_true", help="only say whether it may be closed")
    args = parser.parse_args()
    me = os.environ.get("PWA_SID", "")
    tabs = load_tabs()
    why = refusal(tabs, me)
    if not why and args.check:
        print(f"close_fork_tab: 閉じてよい (元のタブ {next(tab['parent_id'] for tab in tabs if tab.get('id') == me)})")
        return 0
    why = why or close_tab(me)
    print(f"close_fork_tab: 閉じていない: {why}" if why else "close_fork_tab: 閉じた")
    return 1 if why else 0


if __name__ == "__main__":
    sys.exit(main())
