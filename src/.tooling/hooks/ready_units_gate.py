#!/usr/bin/env python3
"""Stop hook: stops a turn once when it closes while a unit of an in-progress plan of this tab's tier can be started.

Called by the Stop of `templates/claude-parent.json`. The judgement is `lib/ready_units.py`; this file reads the payload,
the plans (`plans/*.md` and `work/*/*.md` of the tier of `AGENT_TIER`, `normal` being the root), the conversation record
and the mark of what was already said, and wraps the stop as `{"decision": "block", "reason": ...}`.

Silent when: `stop_hook_active` is true, the tab is a child (`AGENT_CHILD=1`), no unit can be started (the record is not
opened then), an utterance of the operator in the turn (the one that opened it or one typed while working) asks or says
to stop (the words of `lib/answer_only.py`), the tab was told to hold still and the operator has not spoken since
(`lib/answer_only_store.py`), the turn holds the client's closing request or a step of the close
(`is_closing_step` of `lib/close_announce.py`), the same set of units was said in this conversation within 30 minutes, or
anything cannot be read or written (fail-open).

The marks are `<session>.json` under `$READY_UNITS_STATE_DIR`, else `$AGENT_PLATFORM_ROOT/state/ready-units/`, else
`~/.local/state/agent-ready-units/`.

Tests: tests/test-ready-units-gate.sh. To turn it off, take its line out of `templates/claude-parent.json`.
"""
from __future__ import annotations

import json
import os
import re
import sys
import time
from pathlib import Path

TOOLING = Path(__file__).resolve().parents[1]
sys.path[:0] = [str(TOOLING / "hooks"), str(TOOLING / "lib")]

from answer_only import answer_only_words  # noqa: E402
from answer_only_store import AnswerOnlyStore  # noqa: E402
from close_announce import content_blocks, is_closing_step, is_turn_start  # noqa: E402
from close_announce_gate import current_turn, is_opener  # noqa: E402
from operator_words import utterance_text  # noqa: E402
from ready_units import (CLOSE_REQUEST, REPEAT_SECONDS, ReadyUnit, block_reason, is_recently_said,  # noqa: E402
                         ready_units, set_key)
from tier_paths import is_tier  # noqa: E402
from unit_table import WORK_GLOB, is_held_back, is_plan_in_progress, unit_tables  # noqa: E402

CHILD_MARK = "1"
ROOT_TIER = "normal"
PLAN_GLOBS = ("plans/*.md", WORK_GLOB)
STATE_ENV = "READY_UNITS_STATE_DIR"  # the tests put the marks in a throwaway folder
STALE_SECONDS = 2 * 24 * 3600  # the marks of conversations that ended
UNSAFE_NAME = re.compile(r"[^A-Za-z0-9_.-]")


def tier_folder() -> Path | None:
    """The folder of this tab's tier, or None when `AGENT_TIER` names no tier of the agent."""
    root = Path(os.environ.get("AGENT_ROOT") or TOOLING.parent)
    tier = os.environ.get("AGENT_TIER") or ROOT_TIER
    if tier == ROOT_TIER:
        return root
    return root / tier if is_tier(tier) and (root / tier).is_dir() else None


def units_of_tier(folder: Path) -> list[ReadyUnit]:
    """The units that can be started in the in-progress plans of a tier. A plan that cannot be read names nothing."""
    found = []
    for path in (path for pattern in PLAN_GLOBS for path in sorted(folder.glob(pattern))):
        if is_held_back(path.relative_to(folder).parts):
            continue
        try:
            lines = path.read_text(encoding="utf-8").splitlines()
        except (OSError, UnicodeDecodeError):
            continue
        if not is_plan_in_progress(lines):
            continue
        for table in unit_tables(lines):
            found.extend(ready_units(path.relative_to(folder).as_posix(), table))
    return found


def said_text(row: dict) -> str:
    """The text of a row that starts a turn: an utterance, or one that arrived while working."""
    if row.get("type") == "attachment":
        content = (row.get("attachment") or {}).get("prompt")
    else:
        content = (row.get("message") or {}).get("content")
    if isinstance(content, str):
        return content
    blocks = content if isinstance(content, list) else content_blocks(row)
    return "\n".join(block.get("text") or "" for block in blocks if isinstance(block, dict))


def asks_for_answer_only(row: dict) -> bool:
    """Whether a row is an utterance of the operator with a question or with words that say to stop."""
    # the words are read from the raw utterance: `answer_only` leaves pasted text and envelopes out of it
    if not answer_only_words(said_text(row)):
        return False
    # only now is the guard asked for the client's own opening lines: most turns hold none of the words
    from client_openings import all_openings  # noqa: PLC0415
    return utterance_text(row, all_openings()) is not None


def has_entered_close(rows: list[dict]) -> bool:
    """Whether a tool call of the turn is a step of the close alone (the skill, the rollover).
    A write to the journal or a `log.md` is not one: a turn at work writes them too."""
    return any(is_closing_step(block)
               for row in rows if row.get("type") == "assistant"
               for block in content_blocks(row) if isinstance(block, dict) and block.get("type") == "tool_use")


def is_quiet_turn(path: str) -> bool:
    """Whether the record says to stay silent, or cannot say what turn this is."""
    rows = current_turn(path, is_opener)
    if not rows or has_entered_close(rows):
        return True
    heard = [row for row in rows if is_turn_start(row)]
    return any(CLOSE_REQUEST.search(said_text(row)) or asks_for_answer_only(row) for row in heard)


def state_folder() -> Path:
    override = os.environ.get(STATE_ENV)
    if override:
        return Path(override)
    platform = os.environ.get("AGENT_PLATFORM_ROOT")
    if platform:
        return Path(platform) / "state" / "ready-units"
    return Path.home() / ".local" / "state" / "agent-ready-units"


def read_marks(file: Path, now: float) -> dict[str, float]:
    """The sets said within the repeat time; a missing or broken file holds none."""
    try:
        marks = json.loads(file.read_text(encoding="utf-8"))
        return {key: at for key, at in marks.items() if now - at < REPEAT_SECONDS}
    except (OSError, ValueError, AttributeError, TypeError):
        return {}


def remember(session: str, key: str) -> bool:
    """Marks the set as said. False when this conversation was told it within the repeat time."""
    now = time.time()
    folder = state_folder()
    file = folder / f"{UNSAFE_NAME.sub('_', session)}.json"
    marks = read_marks(file, now)
    if is_recently_said(marks, key, now):
        return False
    folder.mkdir(parents=True, exist_ok=True)
    file.write_text(json.dumps({**marks, key: now}, ensure_ascii=False), encoding="utf-8")
    for old in folder.glob("*.json"):
        if old.stat().st_mtime < now - STALE_SECONDS:
            old.unlink(missing_ok=True)
    return True


def reason_to_block(payload: dict) -> str | None:
    """The reason to stop the turn, or None to let it close. The cheap conditions come first."""
    if payload.get("stop_hook_active") or os.environ.get("AGENT_CHILD") == CHILD_MARK:
        return None
    session = payload.get("session_id")
    path = payload.get("transcript_path")
    if not isinstance(session, str) or not session or not isinstance(path, str):
        return None
    if AnswerOnlyStore().is_held(session):
        return None
    folder = tier_folder()
    units = units_of_tier(folder) if folder else []
    if not units or not os.path.isfile(path) or is_quiet_turn(path):
        return None
    return block_reason(units) if remember(session, set_key(units)) else None


def main() -> int:
    try:
        reason = reason_to_block(json.load(sys.stdin))
        if reason:
            print(json.dumps({"decision": "block", "reason": reason}, ensure_ascii=False))
    except Exception:  # noqa: BLE001  a hook never fails the turn
        return 0
    return 0


if __name__ == "__main__":
    sys.exit(main())
