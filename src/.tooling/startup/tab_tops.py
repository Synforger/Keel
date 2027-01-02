#!/usr/bin/env python3
"""生きているタブ 1 つずつについて、メモから開くトップページが決まった形か (面の中身・設計図・直下・link) を確かめる。

使い方:
- `python3 tab_tops.py` (起動と締めの検査 steps.sh が呼ぶ): 起動した階層のタブだけを見て 1 行 `tab_tops: <形の揃わないタブの数> (…)`。
  階層は環境変数 `AGENT_TIER` (無ければ `normal`)。タブの一覧が読めない時は `tab_tops: UNKNOWN (<理由>)`
- `python3 tab_tops.py --all`: このエージェントの全部の階層のタブを 1 本ずつ並べた表 (Markdown) を出し、揃わない物が在れば 1 で終わる

見る相手は、`tabs list` で階層が分かる (`normal` と `tiers/…`) この機械のタブのうち、子のタブと fork を除く物
(子と fork は自分のページを持たず、メモは元のタブのページを開く)。1 本ごとの判定は skill `explainer-pages` の
check-tab-links.py (面の中身は同じ folder の tab_top.py) で、ここでは足さない。階層に設計図が無い物だけをここで数える。
"""

from __future__ import annotations

import argparse
import importlib.util
import os
import re
import subprocess
import sys
from dataclasses import dataclass
from pathlib import Path

HERE = Path(__file__).resolve().parent
ROOT = HERE.parent.parent
sys.path.insert(0, str(HERE.parent / "lib"))
from client_tabs import client_tabs  # noqa: E402

SCRIPTS = Path(".claude/skills/explainer-pages/scripts")
NORMAL_TIER = "normal"
TABS_TIMEOUT_S = 20
TABS_ENV = "TAB_TOPS_TABS"
SHOWN_TABS = 3
CHILD_MARK = "= 子のタブ"
TAB_LINE = re.compile(r"^(ses_\w+)\s+(normal|tiers/\S+)\s")


@dataclass(frozen=True)
class Tab:
    """一覧の 1 本。"""

    id: str
    tier: str
    name: str


def live_tabs() -> tuple[list[Tab], str | None]:
    """`tabs list` のうち、ページを持つはずのタブと、読めなかった理由。"""
    command = client_tabs(TABS_ENV)
    if command is None:
        return [], "tabs の命令が無い"
    try:
        done = subprocess.run([command, "list"], capture_output=True, text=True, timeout=TABS_TIMEOUT_S, check=False)
    except (OSError, subprocess.SubprocessError) as error:
        return [], type(error).__name__
    if done.returncode != 0:
        return [], f"tabs list が {done.returncode} で終わった"
    found = []
    for line in done.stdout.splitlines():
        matched = TAB_LINE.match(line)
        if matched and CHILD_MARK not in line:
            name = re.split(r"\s{2,}", line.split("  (= ")[0].strip())[-1]
            found.append(Tab(matched.group(1), matched.group(2), name))
    return found, None


def _page_check(root: Path):
    """check-tab-links.py の check (file の名前に `-` が在るので、path から読み込む)。"""
    path = root / SCRIPTS / "check-tab-links.py"
    spec = importlib.util.spec_from_file_location("check_tab_links", path)
    if spec is None or spec.loader is None:
        raise ImportError(str(path))
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module.check


def problems_of(root: Path, tab: Tab, check) -> list[str]:
    """1 本のタブの抜け。"""
    tier_dir = root if tab.tier == NORMAL_TIER else root / tab.tier
    pages = tier_dir / "pages"
    problems = [] if (pages / "design" / "index.html").is_file() else ["階層に設計図 (pages/design/) が無い"]
    return problems + check(pages / tab.id)


def table(root: Path, tabs: list[Tab], check) -> tuple[list[str], int]:
    """全部のタブを並べた表と、揃わないタブの数。"""
    sys.path.insert(0, str(root / SCRIPTS))
    from tab_top import main_of  # noqa: PLC0415 - it lies in the skill of the root that is looked at

    lines = ["| タブ | 階層 | 最初の面 | 揃っているか | 抜け |", "|---|---|---|---|---|"]
    bad = 0
    for tab in sorted(tabs, key=lambda each: (each.tier != NORMAL_TIER, each.tier)):
        problems = problems_of(root, tab, check)
        bad += bool(problems)
        said = "<br>".join(problems).replace("|", "\\|")
        shown = main_of((root if tab.tier == NORMAL_TIER else root / tab.tier) / "pages" / tab.id).replace("|", "\\|")
        lines.append(f"| {tab.name} | {tab.tier} | {shown or '(まだ)'} | {'⬜' if problems else '✅'} | {said} |")
    return lines, bad


def main() -> int:
    parser = argparse.ArgumentParser(description="タブのトップページの形を確かめる")
    parser.add_argument("--root", type=Path, default=ROOT)
    parser.add_argument("--all", action="store_true", help="全部の階層のタブを表にする")
    args = parser.parse_args()
    tabs, problem = live_tabs()
    if problem:
        print(f"tab_tops: UNKNOWN ({problem})")
        return 1 if args.all else 0
    check = _page_check(args.root)
    if args.all:
        lines, bad = table(args.root, tabs, check)
        print("\n".join([*lines, "", f"タブ {len(tabs)} 本のうち、揃っていない物 {bad} 本"]))
        return 1 if bad else 0
    tier = os.environ.get("AGENT_TIER") or NORMAL_TIER
    found = [(tab, problems) for tab in tabs if tab.tier == tier and (problems := problems_of(args.root, tab, check))]
    shown = " / ".join(f"{tab.name}: {problems[0]}" + (f" ほか {len(problems) - 1} 件" if len(problems) > 1 else "")
                       for tab, problems in found[:SHOWN_TABS])
    print(f"tab_tops: {len(found)}" + (f" ({shown})" if found else ""))
    return 0


if __name__ == "__main__":
    sys.exit(main())
