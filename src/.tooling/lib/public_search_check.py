"""公開の検索へ送る語を、送る前に番人の判定に通す。呼ぶのは網へ語を送る道具 (work/find_image.py)。

番人が命令の行から外への送りと読むのは、送り先と送る物が見える形だけで、道具の中で組んだ URL に載る語は見えない。だから
道具の側で、番人の送りの判定 (send-scan.py) に訊く。宛先は Claude Code の WebSearch を名乗り、同じ語が検索の道具と
この道具で違う答えにならないようにする。番人を入れていない機械は、見張る語を持たないのでそのまま通す。入っているのに
答えが取れない時は、確かめられない語を送らないように断る。
"""

import subprocess
import sys
import tempfile
from pathlib import Path

SCANNERS = Path(".git-hooks/scanners")
SEND_SCAN = "send-scan.py"
SEARCH_DESTINATION = "WebSearch"
TIMEOUT_SECONDS = 60


def refusal(words: str) -> str | None:
    """`words` を公開の検索へ送れない理由。送ってよければ `None`。"""
    scanners = Path.home() / SCANNERS
    if not scanners.is_dir():
        return None
    with tempfile.NamedTemporaryFile("w", encoding="utf-8", suffix=".txt") as handle:
        handle.write(words)
        handle.flush()
        command = [sys.executable, str(scanners / SEND_SCAN), "--dest", SEARCH_DESTINATION, "--web-lookup", "--text", handle.name]
        try:
            done = subprocess.run(command, stdin=subprocess.DEVNULL, capture_output=True, text=True, timeout=TIMEOUT_SECONDS)
        except (OSError, subprocess.TimeoutExpired) as error:
            return f"番人が答えない ({type(error).__name__})"
    if done.returncode == 0:
        return None
    said = (done.stderr or done.stdout).strip()
    return said or f"番人の判定が {done.returncode} で終わった"
