#!/usr/bin/env python3
"""階層の頭のタブ (= 子でないタブ) の会話を選び、 その記録を turn ごとの呼びの数にする読み書きの部品 (= 読むだけ。 中身は写さない)。

呼ぶのは `startup/parent_hands_line.py`。 数え方の判定は `parent_hands.py`。
- 頭の会話 = 固定費の記録 (`$AGENT_PLATFORM_ROOT/state/token-usage/fixed.jsonl`) の起動の行のうち、 子でなく、 エージェントの folder の
  名前と階層が合う行の session
- 記録は session id で名指して引く (= 機械の記録を全部開く形は、 境界を読んだタブで番人が止める)。 窓より前に最後に書かれた記録は開かない
- 行の JSON は、 道具の呼びか user の行の印が在る物だけ解く (= 道具の結果の大きい行を解く時間を省く)
"""

from __future__ import annotations

import json
import os
from collections.abc import Iterator
from datetime import datetime
from pathlib import Path
from typing import Any

from parent_hands import TurnHands, split_turns
from record_folders import records_of

FIXED_PARTS = ("state", "token-usage", "fixed.jsonl")
ROW_MARKS = ('"type":"user"', '"tool_use"')


def fixed_path() -> Path:
    """固定費の記録の在処 (= `AGENT_PLATFORM_ROOT`、 無ければ `~/agent-platform`)。"""
    root = os.environ.get("AGENT_PLATFORM_ROOT") or os.path.expanduser("~/agent-platform")
    return Path(root).joinpath(*FIXED_PARTS)


def head_sessions(fixed: Path, agent: str) -> dict[str, list[str]]:
    """階層 → その階層の頭の会話の session id (= 起動の行の順)。 記録が無い・読めない時は空。"""
    found: dict[str, list[str]] = {}
    try:
        with fixed.open(encoding="utf-8") as handle:
            for line in handle:
                try:
                    row = json.loads(line)
                except ValueError:
                    continue
                if (not isinstance(row, dict) or row.get("phase") != "startup" or row.get("child")
                        or row.get("agent_dir") != agent or not row.get("session") or not row.get("tier")):
                    continue
                sessions = found.setdefault(str(row["tier"]), [])
                if row["session"] not in sessions:
                    sessions.append(str(row["session"]))
    except OSError:
        return {}
    return found


def transcript_of(home: Path, session: str) -> Path | None:
    """session id の記録 (= 口座の folder のどれか)。 無ければ None。"""
    return next(iter(records_of(home, session)), None)


def transcript_rows(path: Path) -> Iterator[dict[str, Any]]:
    """記録の行のうち、 turn の割りと呼びの数えに要る行 (= user の行と、 道具の呼びを持つ行)。 読めない行は飛ばす。"""
    with path.open(encoding="utf-8", errors="replace") as handle:
        for line in handle:
            if not any(mark in line for mark in ROW_MARKS):
                continue
            try:
                row = json.loads(line)
            except ValueError:
                continue
            if isinstance(row, dict):
                yield row


def tier_turns(home: Path, sessions: list[str], since: datetime) -> list[TurnHands]:
    """会話の列の turn を全部 (= `since` より前に最後に書かれた記録は開かない)。"""
    turns: list[TurnHands] = []
    for session in sessions:
        path = transcript_of(home, session)
        if path is None:
            continue
        try:
            if path.stat().st_mtime < since.timestamp():
                continue
            turns += split_turns(transcript_rows(path), since)
        except OSError:
            continue
    return turns
