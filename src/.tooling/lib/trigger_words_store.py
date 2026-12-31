#!/usr/bin/env python3
"""手順書の表から作った shell の写し (= `trigger_words.shell_filter` の本文) の読み書き。 この機械だけの物で git に載せない。

呼ぶのは `hooks/skill_gate.py`。 置き場は `$SKILL_GATE_WORDS`、 無ければエージェントの `.tooling/_output/skill-words.sh`。
`templates/claude-settings.json` の Bash の行が、 表か作る部品が写しより新しいかを見て、 新しければ hook を起こすので、
置き場の決め方と古さの見方はその行と揃える (試験が本物の行に当てる)。
書けない時は何もしない (= 写しが無ければ行は hook を起こす)。 試験は tests/test-skill-gate.sh。
"""

from __future__ import annotations

import os
from collections.abc import Iterable
from pathlib import Path

CACHE_PARTS = (".tooling", "_output", "skill-words.sh")


def words_path(root: Path) -> Path:
    """写しの置き場 (= 試験は `SKILL_GATE_WORDS` で差し替える)。"""
    override = os.environ.get("SKILL_GATE_WORDS")
    return Path(override) if override else root.joinpath(*CACHE_PARTS)


def is_stale(path: Path, sources: Iterable[Path]) -> bool:
    """写しが無いか、 元の file のどれかより古いか (= 無い元は数えない)。"""
    try:
        written = path.stat().st_mtime
    except OSError:
        return True
    return any(source.exists() and source.stat().st_mtime > written for source in sources)


def save_words(path: Path, text: str) -> None:
    """写しを一度に置き換える (= 読む側の shell が書きかけを読まない)。"""
    partial = path.with_name(f"{path.name}.{os.getpid()}")
    try:
        path.parent.mkdir(parents=True, exist_ok=True)
        partial.write_text(text, encoding="utf-8")
        os.replace(partial, path)
    except OSError:
        partial.unlink(missing_ok=True)
