#!/usr/bin/env python3
"""「待って」の印の読み書き (= この機械だけの物。 git には載せない)。

呼ぶのは `hooks/answer_only_mark.py` (印を置く・外す)・`hooks/answer_only_gate.py` (印を読む)・
`hooks/ready_units_gate.py` (印の有無を見る)。
置き場は `$ANSWER_ONLY_STATE_DIR`、 無ければ `$AGENT_PLATFORM_ROOT/state/answer-only/`、 それも無ければ
`~/.local/state/agent-answer-only/`。 中身は発話の語と時刻。
印 (`hold-<タブ>.json`) は、 操作者の次の発話だけが外すか置き直す。 Stop も、 別のタブの連絡や知らせで開いた turn も外さない。
タブの id (`PWA_SID`、 無ければ session) に付くので、 入れ替えで会話が変わっても残る。 client の締めの頼みの turn だけは通す。
古くなっても消さない。
`templates/claude-parent.json` の道具の前の行は、 印の file が無ければ python を起こさないので、 置き場の決め方と file の名前は
その行の shell と揃える (試験が両方を同じ印に当てる)。
読めない・書けない時は、 印が無かった事にして通す (= fail-open)。 試験は tests/test-answer-only-gate.sh。
"""

from __future__ import annotations

import json
import os
import re
import time
from pathlib import Path

UNSAFE_NAME = re.compile(r"[^A-Za-z0-9_.-]")
HOLD_PREFIX = "hold-"


def default_directory() -> Path:
    """印の置き場 (= 試験は `ANSWER_ONLY_STATE_DIR` で差し替える)。"""
    override = os.environ.get("ANSWER_ONLY_STATE_DIR")
    if override:
        return Path(override)
    root = os.environ.get("AGENT_PLATFORM_ROOT")
    if root:
        return Path(root) / "state" / "answer-only"
    return Path.home() / ".local" / "state" / "agent-answer-only"


class AnswerOnlyStore:
    """次の操作者の発話まで持ち続ける印 (タブごと) の読み書き。"""

    def __init__(self, directory: Path | None = None, *, tab: str | None = None) -> None:
        self.directory = directory or default_directory()
        self.tab = os.environ.get("PWA_SID", "") if tab is None else tab

    def hold(self, session: str, words: list[str]) -> None:
        """次の操作者の発話まで持ち続ける印を置く。"""
        self._save(self._hold_file(session), {"words": words, "at": time.time()})

    def clear(self, session: str) -> None:
        """印を外す (= 無ければ何もしない)。"""
        self._hold_file(session).unlink(missing_ok=True)

    def pass_closing(self, session: str) -> None:
        """締めの頼みで開いた turn を通す。 印は残す。"""
        held = self._load(self._hold_file(session))
        if held:
            held.pop("prompt_id", None)
            self._save(self._hold_file(session), {**held, "is_closing": True})

    def keep_closing_for_prompt(self, session: str, prompt_id: str) -> None:
        """turn が閉じようとする所で、 締めの通し札をこの `prompt_id` の間だけの物にする。 前の id の物と、 id の分からない時の物は外す。
        ほかの Stop の hook は並んで走るので、 差し戻すかはここから見えない。 差し戻しで続く turn は同じ id を持つ。"""
        held = self._load(self._hold_file(session))
        if not held.get("is_closing"):
            return
        if prompt_id and held.get("prompt_id") in (None, prompt_id):
            held["prompt_id"] = prompt_id
        else:
            del held["is_closing"]
            held.pop("prompt_id", None)
        self._save(self._hold_file(session), held)

    def is_held(self, session: str) -> bool:
        """印が在るか。"""
        return bool(self._load(self._hold_file(session)))

    def words(self, session: str, prompt_id: str) -> list[str]:
        """この呼び出しに効く印の語 (= 印が無い・読めない・締めの turn の時は空)。"""
        found = self._load(self._hold_file(session))
        if found.get("is_closing") and found.get("prompt_id") in (None, prompt_id):
            return []
        words = found.get("words")
        return [word for word in words if isinstance(word, str)] if isinstance(words, list) else []

    def _load(self, file: Path) -> dict:
        try:
            found = json.loads(file.read_text(encoding="utf-8"))
        except (OSError, ValueError):
            return {}
        return found if isinstance(found, dict) else {}

    def _save(self, file: Path, record: dict) -> None:
        self.directory.mkdir(parents=True, exist_ok=True)
        file.write_text(json.dumps(record, ensure_ascii=False), encoding="utf-8")

    def _hold_file(self, session: str) -> Path:
        return self.directory / f"{HOLD_PREFIX}{UNSAFE_NAME.sub('_', self.tab or session) or 'unknown'}.json"
