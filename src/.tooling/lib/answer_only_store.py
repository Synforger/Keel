#!/usr/bin/env python3
"""「答えだけ」の印の読み書き (= この機械だけの物。 git には載せない)。

呼ぶのは `hooks/answer_only_mark.py` (印を置く・外す)・`hooks/answer_only_gate.py` (印を読む)・
`hooks/ready_units_gate.py` (持ち続ける印の有無を見る)。
置き場は `$ANSWER_ONLY_STATE_DIR`、 無ければ `$AGENT_PLATFORM_ROOT/state/answer-only/`、 それも無ければ
`~/.local/state/agent-answer-only/`。 中身は発話の語と時刻。 印は 2 種類で、 どちらも操作者の次の発話が外すか置き直す。
- その turn だけの印 (`<session>.json`): turn の終わり (Stop) が、 その turn の `prompt_id` を書く。 ほかの Stop の hook が差し戻して turn が
  続く間は同じ id なので効き続け、 id の違う呼び出し (= 次の turn) には効かない。 `STALE_SECONDS` より古い物は、 置く時に消す (= 終わった session の分)
- 持ち続ける印 (`hold-<タブ>.json`): Stop も、 別のタブの連絡や知らせで開いた turn も外さない。 タブの id (`PWA_SID`、 無ければ session) に
  付くので、 入れ替えで会話が変わっても残る。 client の締めの頼みの turn だけは通す。 古くなっても消さない
読めない・書けない時は、 印が無かった事にして通す (= fail-open)。 試験は tests/test-answer-only-gate.sh。
"""

from __future__ import annotations

import json
import os
import re
import time
from pathlib import Path

STALE_SECONDS = 2 * 24 * 3600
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
    """その turn だけの印 (session ごと) と、 持ち続ける印 (タブごと) の読み書き。"""

    def __init__(self, directory: Path | None = None, *, tab: str | None = None) -> None:
        self.directory = directory or default_directory()
        self.tab = os.environ.get("PWA_SID", "") if tab is None else tab

    def mark(self, session: str, words: list[str]) -> None:
        """その turn だけの印を置き、 持ち続ける印を外し、 古い印を消す。"""
        self._hold_file(session).unlink(missing_ok=True)
        self._save(self._file(session), {"words": words, "at": time.time()})
        self._prune()

    def hold(self, session: str, words: list[str]) -> None:
        """次の操作者の発話まで持ち続ける印を置く。"""
        self._file(session).unlink(missing_ok=True)
        self._save(self._hold_file(session), {"words": words, "at": time.time()})

    def clear(self, session: str) -> None:
        """2 種類の印を外す (= 無ければ何もしない)。"""
        self._file(session).unlink(missing_ok=True)
        self._hold_file(session).unlink(missing_ok=True)

    def pass_closing(self, session: str) -> None:
        """締めの頼みで開いた turn を通す。 持ち続ける印は残し、 その turn だけの印は外す。"""
        self._file(session).unlink(missing_ok=True)
        held = self._load(self._hold_file(session))
        if held:
            held.pop("prompt_id", None)
            self._save(self._hold_file(session), {**held, "is_closing": True})

    def keep_for_prompt(self, session: str, prompt_id: str) -> None:
        """turn が閉じようとする所で、 その turn だけの印と締めの通し札を、 この `prompt_id` の間だけの物にする。
        前の id の物と、 id の分からない時の物は外す。"""
        found = self._load(self._file(session))
        if not prompt_id or found.get("prompt_id") not in (None, prompt_id):
            self._file(session).unlink(missing_ok=True)
        elif found:
            self._save(self._file(session), {**found, "prompt_id": prompt_id})
        held = self._load(self._hold_file(session))
        if held.get("is_closing"):
            if prompt_id and held.get("prompt_id") in (None, prompt_id):
                held["prompt_id"] = prompt_id
            else:
                del held["is_closing"]
                held.pop("prompt_id", None)
            self._save(self._hold_file(session), held)

    def is_held(self, session: str) -> bool:
        """持ち続ける印が在るか。"""
        return bool(self._load(self._hold_file(session)))

    def words(self, session: str, prompt_id: str) -> list[str]:
        """この呼び出しに効く印の語 (= 印が無い・読めない・前の turn の物・締めの turn の時は空)。"""
        found = self._load(self._hold_file(session))
        if found:
            if found.get("is_closing") and found.get("prompt_id") in (None, prompt_id):
                return []
        else:
            found = self._load(self._file(session))
            if found.get("prompt_id") not in (None, prompt_id):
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

    def _file(self, session: str) -> Path:
        return self.directory / f"{UNSAFE_NAME.sub('_', session) or 'unknown'}.json"

    def _hold_file(self, session: str) -> Path:
        return self.directory / f"{HOLD_PREFIX}{UNSAFE_NAME.sub('_', self.tab or session) or 'unknown'}.json"

    def _prune(self) -> None:
        limit = time.time() - STALE_SECONDS
        for old in self.directory.glob("*.json"):
            if old.name.startswith(HOLD_PREFIX):
                continue
            try:
                if old.stat().st_mtime < limit:
                    old.unlink()
            except OSError:
                continue
