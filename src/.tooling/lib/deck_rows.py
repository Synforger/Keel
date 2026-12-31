"""Deck の行を 1 回の一覧で引く口 (= `tabs deck list --state all --json`)。

呼ぶのは work/plan_run.py の `status <計画の md>` (= 単位の表が名指した行の見積もりと実績)。`tabs` の命令は
環境変数 `PLAN_DECK_TABS` で差し替えられる (試験が作り物を渡すため)。試験は tests/test-plan-cost.sh。
"""

import json
import subprocess

from client_tabs import client_tabs

#: 混んだ Deck は一覧 1 回に 20 秒ほどかかる。その 3 倍
TIMEOUT_SECONDS = 60


def load_rows(books: list[str]) -> tuple[dict[str, dict], str]:
    """`books` の帳面の行を全部、`帳面#番号` で引ける形で返す。2 つ目は引けなかった理由 (引けた時は空)。"""
    tabs = client_tabs("PLAN_DECK_TABS")
    if tabs is None:
        return {}, "`tabs` の命令が無い"
    words = [tabs, "deck", "list", "--state", "all", "--book", ",".join(books), "--json"]
    try:
        done = subprocess.run(words, capture_output=True, text=True, timeout=TIMEOUT_SECONDS, check=False)
    except subprocess.TimeoutExpired:
        return {}, f"{TIMEOUT_SECONDS} 秒で返事が無い"
    except OSError as error:
        return {}, str(error)
    try:
        return {f"{row['book']}#{row['id']}": row for row in json.loads(done.stdout)["items"]}, ""
    except (ValueError, KeyError, TypeError):
        return {}, f"返事が読めない: {(done.stderr or done.stdout).strip()[:80]}"
