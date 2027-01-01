#!/bin/bash
# loft-pages.sh - 起動の検査の 1 行: 全部の段の設計図のページを今のコードに合わせ、前の回に作れなかった段か、
# 説明の見直しが要る段 (「要確認」) が在れば `loft_pages:` を出す。 全部そろっている時は何も出さない。
# steps.sh の `step_loft_pages` が常駐の測りの中で呼ぶ (= 器の更新が新しい commit を取り込んだ回と、 1 時間に 1 回)。
# 作り直しは、 コードが変わった段が在ると混んだ機械で数分かかる。 ほかの測りの締め切りを食わないよう、 別の process で流し、 ここでは待たない。
# 作るのは道具 Loft の `loft rebuild` で、 AI は呼ばない。 道具の無い機械では何もしない。
set -uo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
PLATFORM="${AGENT_PLATFORM_ROOT:-$(cd "$ROOT/../.." && pwd)}"
LOFT="$PLATFORM/tools/Loft/src"
OUT="$PLATFORM/state/startup/$(basename "$ROOT")/loft-pages"
[ -d "$LOFT" ] || exit 0
mkdir -p "$OUT"
[ -f "$OUT/line.txt" ] && grep -vE '^loft_pages: ok \([^;]*\)$' "$OUT/line.txt"

# 前の回がまだ走っていれば重ねない。 途中で落ちた回の印は、 1 時間で古いとみなす
find "$OUT/running" -maxdepth 0 -mmin +60 -exec rmdir {} \; 2>/dev/null
mkdir "$OUT/running" 2>/dev/null || exit 0
(
    trap 'rmdir "$OUT/running"' EXIT
    if PYTHONPATH="$LOFT" nice -n 10 python3 -m loft rebuild "$ROOT" >"$OUT/next.txt" 2>"$OUT/error.txt"; then
        mv "$OUT/next.txt" "$OUT/line.txt"
    else
        echo "loft_pages: FAILED ($(tail -n 1 "$OUT/error.txt"))" >"$OUT/line.txt"
    fi
) </dev/null >/dev/null 2>&1 &
