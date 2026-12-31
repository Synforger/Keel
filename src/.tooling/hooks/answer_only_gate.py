#!/usr/bin/env python3
"""答えだけを求められた turn に、 書く手を止める hook の入口 (= 印を置くのは `answer_only_mark.py`)。

`templates/claude-parent.json` の PreToolUse (matcher は書く手になりうる道具と `mcp__.*`) から呼ぶ。 その session に印が在り、 道具の呼び出しが書く手 (`lib/answer_only.py`) なら、
操作者の原文の語を出す 1 行の理由で止める。 読む手と、 印の無い session は黙って通す。 印が効く長さ (その turn の間か、 次の操作者の発話まで) は `lib/answer_only_store.py` が持つ。
読めない入力・印は黙って通す (= fail-open)。 試験は tests/test-answer-only-gate.sh。 外す時は `templates/claude-parent.json` のこの 1 行を消す。
"""
import json
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "lib"))

from answer_only import is_writing_call, refusal  # noqa: E402
from answer_only_store import AnswerOnlyStore  # noqa: E402


def main() -> int:
    try:
        payload = json.load(sys.stdin)
        session = payload.get("session_id") or ""
        store = AnswerOnlyStore()
        words = store.words(session, payload.get("prompt_id") or "")
        if words and is_writing_call(payload.get("tool_name") or "", payload.get("tool_input") or {}):
            print(json.dumps({"hookSpecificOutput": {
                "hookEventName": "PreToolUse", "permissionDecision": "deny", "permissionDecisionReason": refusal(words, is_held=store.is_held(session)),
            }}, ensure_ascii=False))
    except Exception:  # noqa: BLE001  hook は何があっても作業を止めない
        return 0
    return 0


if __name__ == "__main__":
    sys.exit(main())
