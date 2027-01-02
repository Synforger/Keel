"""タブのトップページの頭 (= `pages/_common/tab-top.js` が出す、何をする所か・動き・今・設計図への入口) の元 `<タブの folder>/top.json` の
形を確かめる部品。呼ぶのは check-tab-links.py と、起動の検査 `.tooling/startup/tab_tops.py`。

`top.json` の欄:
- `flow` (必須): 動きの図。左から右へ並ぶ箱 `{"name", "note", "href"}` の並び (`note` と `href` は無くてよい)。箱は FLOW_MIN〜FLOW_MAX 個
- `done`・`open`・`next` (必須): できた・まだ・次。1 行は文字列か `{"text", "href"}`。`done` と `next` は 1 行以上、どの欄も LINES_MAX 行まで
- `updated` (必須): この中身が今だと確かめた日 `YYYY-MM-DD`
- `what`: 何をする所か。書かなければ、階層の設計図の「何のためか」の答えが出る。設計図の無い階層では必須
- `fold`: true なら、頭を 1 行に畳んで出す (押すと開く)。トップページが毎日見る画面そのもので、頭が画面を下へ押し出すタブだけが書く
- `numbers`: 結論を決める数 `{"label", "value"}` の並び

`href` は、タブのトップページから見た相対 path か `http` の URL。相対 path は実在する物だけ。
"""

from __future__ import annotations

import json
import re
from datetime import date
from pathlib import Path
from urllib.parse import unquote

from toc_list import LIST_NAME

FILE_NAME = "top.json"
FLOW_MIN = 3
FLOW_MAX = 7
LINES_MAX = 6
STATE_KEYS = ("done", "open", "next")
#: 1 行以上を求める欄 (`open` は、残りが無い仕事では空でよい)
NEEDED_LINES = ("done", "next")
DAY_PATTERN = re.compile(r"^\d{4}-\d{2}-\d{2}$")
LOG_ENTRY = re.compile(r"^## (\d{4}-\d{2}-\d{2})", re.MULTILINE)
#: 階層の log.md の最後の 1 件が `updated` よりこの日数より新しければ、今の段が古いと読む
STALE_DAYS = 7


def _href_problem(tab_dir: Path, href: object) -> str | None:
    if not isinstance(href, str) or not href:
        return f"href が文字列でない: {href!r}"
    if href.startswith(("#", "http://", "https://")):
        return None
    return None if (tab_dir / unquote(href.split("#", 1)[0])).exists() else f"リンクの先が無い: {href}"


def _flow_problems(tab_dir: Path, flow: object) -> list[str]:
    if not isinstance(flow, list) or not FLOW_MIN <= len(flow) <= FLOW_MAX:
        return [f"flow (動きの図) は箱 {FLOW_MIN}〜{FLOW_MAX} 個の並びで書く"]
    problems = []
    for step in flow:
        if not isinstance(step, dict) or not step.get("name"):
            problems.append(f"flow の箱に name が無い: {step!r}")
        elif "href" in step:
            problems.append(_href_problem(tab_dir, step["href"]))
    return [each for each in problems if each]


def _state_problems(tab_dir: Path, top: dict) -> list[str]:
    problems = []
    for key in STATE_KEYS:
        lines = top.get(key)
        if not isinstance(lines, list):
            problems.append(f"{key} の並びが無い")
            continue
        if key in NEEDED_LINES and not lines:
            problems.append(f"{key} が空")
        if len(lines) > LINES_MAX:
            problems.append(f"{key} が {len(lines)} 行 ({LINES_MAX} 行まで。残りは枝のページへ)")
        for line in lines:
            if isinstance(line, dict):
                problems.append(_href_problem(tab_dir, line.get("href")) if line.get("text") else f"{key} の行に text が無い")
            elif not isinstance(line, str) or not line.strip():
                problems.append(f"{key} に空の行")
    return [each for each in problems if each]


def _day_problem(top: dict, tier_dir: Path) -> str | None:
    """`updated` が日付でないか、階層の log.md の最後の 1 件より STALE_DAYS 日より古い時の 1 行。"""
    written = top.get("updated")
    try:
        day = date.fromisoformat(written) if isinstance(written, str) and DAY_PATTERN.match(written) else None
    except ValueError:
        day = None
    if day is None:
        return "updated が YYYY-MM-DD の日付でない"
    log = tier_dir / "log.md"
    entries = LOG_ENTRY.findall(log.read_text(encoding="utf-8")) if log.is_file() else []
    if entries and (date.fromisoformat(entries[-1]) - day).days > STALE_DAYS:
        return f"今の段が古い (updated {written}、階層の log.md の最後は {entries[-1]})"
    return None


def _design_purpose(pages: Path) -> str:
    """階層の設計図の「何のためか」の答え。無ければ空。"""
    try:
        answers = json.loads((pages / "design" / "design.json").read_text(encoding="utf-8")).get("answers") or {}
    except (OSError, ValueError):
        return ""
    return (answers.get("purpose") or {}).get("text") or ""


def _list_problem(pages: Path) -> str | None:
    """頭は設計図の答えを一覧 `_toc.json` から読む。一覧が設計図と食い違い、答えが頭に出ない時の 1 行。"""
    purpose = _design_purpose(pages)
    try:
        listed = json.loads((pages / LIST_NAME).read_text(encoding="utf-8")).get("design") or {}
    except (OSError, ValueError):
        listed = {}
    if not purpose or listed.get("purpose") == purpose:
        return None
    return f"一覧 {LIST_NAME} が古く、設計図の答えと入口が頭に出ない (install_toc.py --all-tiers で書き直す)"


def problems_of(tab_dir: Path) -> list[str]:
    """`top.json` の抜けを 1 行ずつ返す (無ければ空)。"""
    path = tab_dir / FILE_NAME
    if not path.is_file():
        return [f"{FILE_NAME} が無い (トップページの頭の「今」が空のまま出る)"]
    try:
        top = json.loads(path.read_text(encoding="utf-8"))
    except ValueError as error:
        return [f"{FILE_NAME} が読めない: {error}"]
    if not isinstance(top, dict):
        return [f"{FILE_NAME} が 1 つの object でない"]
    problems = _flow_problems(tab_dir, top.get("flow")) + _state_problems(tab_dir, top)
    if not top.get("what") and not _design_purpose(tab_dir.parent):
        problems.append("what が無く、階層の設計図の「何のためか」にも答えが無い (何をする所かが出ない)")
    if not isinstance(top.get("fold", False), bool):
        problems.append("fold は true か false で書く")
    for number in top.get("numbers") or []:
        if not isinstance(number, dict) or not number.get("label") or not number.get("value"):
            problems.append(f"numbers の 1 つに label か value が無い: {number!r}")
    day = _day_problem(top, tab_dir.parent.parent)
    stale = _list_problem(tab_dir.parent)
    return [f"{FILE_NAME}: {each}" for each in problems + ([day] if day else [])] + ([stale] if stale else [])
