#!/usr/bin/env python3
"""操作者が手を止めろと言った発話に印を置く hook の入口 (= 止めるのは `answer_only_gate.py`)。

`templates/claude-parent.json` の UserPromptSubmit と Stop から呼ぶ。 UserPromptSubmit では payload の `prompt` を `lib/answer_only.py` で判定し、
手を止めろと言う語 (`HOLDING`) が在れば印 (= その語) を置き、 操作者の別の発話は印を外す。 問いの記号や分からないの語だけの発話では置かない。
別のタブの連絡と client の封筒は操作者の発話でないので印に触らず、 client の締めの頼みだけはその turn を通す。
Stop は、 締めの turn の通し札にその turn の `prompt_id` を書く。
読めない入力は黙って通す (= fail-open)。 試験は tests/test-answer-only-gate.sh。 外す時は `templates/claude-parent.json` のこの 2 行を消す。
"""
import json
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "lib"))

from answer_only import answer_only_words, holding_words  # noqa: E402
from answer_only_store import AnswerOnlyStore  # noqa: E402
from operator_words import is_close_request, prompt_words  # noqa: E402


def main() -> int:
    try:
        payload = json.load(sys.stdin)
        session = payload.get("session_id") or ""
        if not session:
            return 0
        store = AnswerOnlyStore()
        if payload.get("hook_event_name") == "Stop":
            store.keep_closing_for_prompt(session, payload.get("prompt_id") or "")
            return 0
        prompt = payload.get("prompt") or ""
        if prompt_words(prompt) is not None:
            words = holding_words(answer_only_words(prompt))
            if words:
                store.hold(session, words)
            else:
                store.clear(session)
        if is_close_request(prompt):
            store.pass_closing(session)
    except Exception:  # noqa: BLE001  hook は何があっても作業を止めない
        return 0
    return 0


if __name__ == "__main__":
    sys.exit(main())
