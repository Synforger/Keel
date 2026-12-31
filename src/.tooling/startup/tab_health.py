"""この機械の client のタブの土台 (= tmux) が 1 本にまとまっているかを、常駐の測り (resident-checks.sh) で見る。

見るのは本番の client の socket の server だけ。試験や測りは自分の client を別の socket に立て、そのタブは本番の一覧に
無いのが正しいので、数えない。

警告にするのは形の崩れだけ (= 線を引く値は持たない):
  - その socket の tmux の server が 2 本以上 (= 開ける file が尽きた server の代わりに、仮の server が立った印)
  - tmux に在るのに、client のタブの一覧に無い session (= 誰も消さない残り物)
数 (= タブの数・24 時間で作られた数・server が開いている file の数と OS の天井) は素の値で同じ行に出す。

  python3 .tooling/startup/tab_health.py
出力は `tab_health: ok (…)` か `tab_health: WARN …` の 1 行。読めない時は `tab_health: UNKNOWN (<理由>)`。
"""

import hashlib
import json
import os
import re
import subprocess
import sys
import time

SENTINEL = re.compile(r"tmux -L (\S+) new-session -d -s claudepwa-sentinel")
DAY = 24 * 3600


def run(cmd: list[str]) -> str:
    try:
        return subprocess.run(cmd, capture_output=True, text=True, timeout=10).stdout
    except (OSError, subprocess.TimeoutExpired):
        return ""


def client_socket(root: str) -> str:
    """本番の client の tmux の socket の名前 (= client の `backend/terminal/runner.py` の `platform_socket_name` と同じ式)。"""
    return "agent-platform-" + hashlib.sha1(os.path.realpath(root).encode()).hexdigest()[:8]


def server_pids(socket: str) -> list[str]:
    """`socket` の名前で立っている client の tmux の server の pid。"""
    pids: list[str] = []
    for line in run(["ps", "-axo", "pid=,command="]).splitlines():
        pid, _, command = line.strip().partition(" ")
        match = SENTINEL.search(command)
        if match and match.group(1) == socket:
            pids.append(pid)
    return pids


def main() -> int:
    root = os.environ.get("AGENT_PLATFORM_ROOT", os.path.expanduser("~/agent-platform"))
    meta_path = os.path.join(root, "state/claude-pwa-client/data/session_meta.json")
    try:
        with open(meta_path, encoding="utf-8") as fh:
            tabs = json.load(fh)
    except (OSError, ValueError) as exc:
        print(f"tab_health: UNKNOWN (タブの一覧を読めない: {type(exc).__name__})")
        return 0
    ids = {t.get("id") for t in tabs}
    recent = sum(1 for t in tabs if time.time() - (t.get("created_at") or 0) < DAY)

    socket = client_socket(root)
    pids = server_pids(socket)
    if not pids:
        print(f"tab_health: UNKNOWN (client の tmux の server が見つからない: socket {socket})")
        return 0

    problems, numbers = [], [f"タブ {len(tabs)} (24 時間で作られた {recent})"]
    limit = run(["launchctl", "limit", "maxfiles"]).split()
    ceiling = limit[1] if len(limit) > 1 else "?"
    if len(pids) > 1:
        problems.append(f"{socket} の server が {len(pids)} 本 (pid {', '.join(pids)})")
    opened = [str(max(len(run(["lsof", "-p", p]).splitlines()) - 1, 0)) for p in pids]
    numbers.append(f"server の開いた file {'/'.join(opened)} (天井 {ceiling})")
    sessions = run(["tmux", "-L", socket, "list-sessions", "-F", "#{session_name}"]).split()
    orphans = [s for s in sessions if s.startswith("pwa-") and s[4:] not in ids]
    if orphans:
        problems.append(f"一覧に無い tmux session {len(orphans)} ({' '.join(orphans)})")

    if problems:
        print(f"tab_health: WARN {' / '.join(problems)} [{' ・'.join(numbers)}]")
    else:
        print(f"tab_health: ok ({'・'.join(numbers)})")
    return 0


if __name__ == "__main__":
    sys.exit(main())
