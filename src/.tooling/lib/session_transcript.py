#!/usr/bin/env python3
"""会話の記録 (= `~/.claude*/projects/<folder-hash>/<session id>.jsonl`) の在処を引く部品。

呼ぶのは `session-end/extract-operator-words.py` (= 操作者の言葉の抜き出し) と `session-end/session-end-precheck.py`。
今の session は session id で名指しで引き、 id が無い時だけ、 そのエージェントの folder の記録のうち一番新しい物に倒す。
「一番新しい file」だけで選ぶと、 並行する別の session の記録を掴むため。
過去の分は `machine_transcripts` が機械の記録を全部返し、 どの会話を読むかは呼ぶ側が session の作業の folder で決める。
口座で絞らないのは、 口座ごとの記録の folder が 1 つの実体への link になりうるため (= 同じ file が 2 つの綴りで見え、
口座の folder だけを読んでも別の口座の会話が混ざる)。 同じ実体は 1 本に数える。
"""

from __future__ import annotations

import sys
from pathlib import Path

from record_folders import record_folders, records_of


def find_transcript(root: Path, home: Path, session_id: str | None) -> tuple[Path | None, str | None]:
    """今の session の記録と session id。 返り値 = (記録の path か None, session id か None)。"""
    if session_id:
        hits = records_of(home, session_id)
        if hits:
            return hits[0], session_id
    encoded = "-" + root.as_posix().strip("/").replace("/", "-")
    hits = [hit for folder in record_folders(home) for hit in (folder / encoded).glob("*.jsonl")]
    if not hits:
        return None, session_id
    newest = max(hits, key=lambda hit: hit.stat().st_mtime)
    return newest, newest.stem


def machine_transcripts(home: Path) -> list[Path]:
    """この機械の全口座の全 session の記録。 link で同じ実体を指す物は 1 本 (= 最初に見えた綴り)。 名前順。 体 (sub-agent) の記録は含めない。"""
    seen: dict[Path, Path] = {}
    for path in sorted(hit for folder in record_folders(home) for hit in folder.glob("*/*.jsonl")):
        seen.setdefault(path.resolve(), path)
    return sorted(seen.values())


if __name__ == "__main__":
    # shell の道具が使う口: <エージェントの folder> <session id か空> → 記録の path (無ければ何も出さない)
    record, _ = find_transcript(Path(sys.argv[1]), Path.home(), sys.argv[2] or None)
    if record:
        print(record)
