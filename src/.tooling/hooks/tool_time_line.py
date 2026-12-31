#!/usr/bin/env python3
"""かかった道具 1 回の秒を、 呼んだエージェントの文脈に返す hook の入口。

`templates/claude-parent.json` の PostToolUse と PostToolUseFailure (= 0 以外で終わった Bash も数える) から呼ぶ。 その行の shell は、
payload の `duration_ms` が 1000 未満ならこの入口を起こさずに終わる。
payload の道具の名前・所要・命令・結果を `lib/tool_time.py` に渡し、 行が返れば出す。 止めない。
読めない入力・所要の無い payload は黙って通す (= fail-open)。 試験は tests/test-tool-time-line.sh。
外す時は `templates/claude-parent.json` のこの 2 行を消す。
"""
import json
import sys
from pathlib import Path
from typing import Any

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "lib"))

from tool_time import slow_note, time_line  # noqa: E402


def lines_of(payload: dict[str, Any]) -> list[str]:
    """この呼びに返す行 (= 無ければ空)。 秒の行が無い呼びには、 何も足さない。"""
    duration = payload.get("duration_ms")
    line = time_line(payload.get("tool_name") or "", duration)
    if line is None:
        return []
    tool_input = payload.get("tool_input")
    command = tool_input.get("command") if isinstance(tool_input, dict) else None
    note = slow_note(duration, str(command or ""), payload.get("tool_response"))
    return [line, note] if note else [line]


def main() -> int:
    try:
        payload = json.load(sys.stdin)
        lines = lines_of(payload)
        if lines:
            event = payload.get("hook_event_name") or "PostToolUse"
            print(json.dumps({"hookSpecificOutput": {"hookEventName": event, "additionalContext": "\n".join(lines)}}, ensure_ascii=False))
    except Exception:  # noqa: BLE001  hook は何があっても作業を止めない
        return 0
    return 0


if __name__ == "__main__":
    sys.exit(main())
