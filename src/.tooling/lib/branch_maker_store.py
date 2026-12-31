"""残り物の branch を作った段を、この機械の記録から読む: branch の reflog、会話の記録の Bash の呼び、session とタブの段。

読むだけで何も書かない。呼ぶのは work/plan_run.py。判定は lib/branch_maker.py。試験 = tests/test-branch-maker.sh。
会話の記録は大きいので、書き始めから最後の書き込みまでの間に branch の生まれを含む file だけを全部読み、Bash の呼びの行のうち、
時刻が当たって作る命令の語を持つ物だけを JSON として読む。branch の名で絞らないのは、`for` の繰り返しで作った branch の名が
命令に字のまま出ないため。
"""

import json
import os
import re
from collections.abc import Iterator
from datetime import datetime
from pathlib import Path

import branch_maker
import session_scope
import session_transcript
import session_views
import usage_records
from repo_leftovers import DEFAULT_OWNER, MAIN_BRANCHES

#: Bash の呼びの行が持つ印。記録の全体を探すのはこの 1 回だけにする (語ごとに全体を探すと 1 語で 0.3〜0.6 秒ずつ足される)
BASH_MARK = b'"Bash"'
#: 作る命令の行が持つ語
CREATING_MARKS = (b"worktree add", b"switch -", b"checkout -", b"branch ")
#: client がタブごとの会話の記録を 1 行ずつ残す控え (器の根から)。行は {"tab", "path"}
TAB_RECORDS_PARTS = ("state", "claude-pwa-client", "data", "tab_records.jsonl")
TIMESTAMP = re.compile(rb'"timestamp":\s*"([^"]+)"')
#: 記録の書き始めの時刻を探す頭の長さ。時刻を持たない行が先に並ぶ記録でも届く長さで、届かなければ全部を読む
HEAD_BYTES = 65_536


def load_makers(repos: list[str], agent_root: str) -> dict[str, dict[str, str]]:
    """repo ごとの branch → 作った段。記録から引けない branch は入れない。引く branch が 1 本も無ければ会話の記録を開かない。

    `agent_root` のエージェントの session だけを数え、今は folder の無い段の名 (改名・削除) は引けない物にする。
    """
    births = {(repo, branch): birth for repo in repos for branch, birth in _births(repo).items()}
    makers: dict[str, dict[str, str]] = {repo: {} for repo in repos}
    if not births:
        return makers
    creations = _creations(sorted(birth.born for birth in births.values()), Path(agent_root))
    tiers = _session_tiers()
    for (repo, branch), birth in births.items():
        for session in branch_maker.maker_sessions(birth, creations):
            tier = tiers.get(session)
            if tier and (tier == DEFAULT_OWNER or os.path.isdir(os.path.join(agent_root, tier))):
                makers[repo][branch] = tier
                break
    return makers


def _session_tiers() -> dict[str, str]:
    """session → 段。

    固定費の記録と今の結び付きに無い session (会話を入れ替えた後の物に起きる) は、client の控えでタブを引き、そのタブの段にする。
    """
    # 固定費の記録と client の一覧から作る session の表は usage_records が持つ
    table = usage_records._tab_table()
    tiers = {session: entry["tier"] for session, entry in table.items() if entry.get("tier")}
    tab_tiers = {entry["tab"]: entry["tier"] for entry in table.values() if entry.get("tab") and entry.get("tier")}
    for line in _text(os.path.join(usage_records.platform_root(), *TAB_RECORDS_PARTS)).splitlines():
        try:
            row = json.loads(line)
            session, tab = os.path.basename(row["path"]).removesuffix(".jsonl"), row["tab"]
        except (ValueError, KeyError, TypeError):
            continue
        if session not in tiers and tab in tab_tiers:
            tiers[session] = tab_tiers[tab]
    return tiers


def _births(repo: str) -> dict[str, branch_maker.Birth]:
    """基準でない手元の branch の生まれ。reflog から読めない branch は入れない。"""
    heads = os.path.join(repo, ".git", "logs", "refs", "heads")
    folders = _worktree_folders(repo)
    births: dict[str, branch_maker.Birth] = {}
    for folder, _, files in os.walk(heads):
        for file in files:
            path = os.path.join(folder, file)
            branch = os.path.relpath(path, heads)
            if branch in MAIN_BRANCHES:
                continue
            birth = branch_maker.birth_of(_text(path), branch, folders.get(branch, set()))
            if birth is not None:
                births[branch] = birth
    return births


def _worktree_folders(repo: str) -> dict[str, set[str]]:
    """branch → それを出している worktree の folder の名。"""
    records = os.path.join(repo, ".git", "worktrees")
    folders: dict[str, set[str]] = {}
    try:
        names = os.listdir(records)
    except OSError:
        return folders
    for name in names:
        head = _text(os.path.join(records, name, "HEAD")).strip()
        link = _text(os.path.join(records, name, "gitdir")).strip()
        if head.startswith("ref: refs/heads/") and link:
            folders.setdefault(head.removeprefix("ref: refs/heads/"), set()).add(os.path.basename(os.path.dirname(link)))
    return folders


def _creations(born_times: list[int], agent_root: Path) -> list[branch_maker.Creation]:
    """このエージェントの session が打った、branch か worktree を作る命令のうち、`born_times` のどれかを作れた時刻の物。"""
    found: list[branch_maker.Creation] = []
    for path in session_transcript.machine_transcripts(Path.home()):
        data = _record_holding(path, born_times)
        if data is None:
            continue
        calls = _creating_calls(data, born_times)
        if calls and _is_of_agent(data, agent_root):
            found.extend(branch_maker.Creation(at, path.stem, names) for at, names in calls)
    return found


def _record_holding(path: Path, born_times: list[int]) -> bytes | None:
    """`born_times` のどれかを作った命令を持ち得る記録の中身。持ち得ない記録と読めない記録は None。"""
    try:
        written = path.stat().st_mtime
        with open(path, "rb") as handle:
            head = handle.read(HEAD_BYTES)
            stamp = TIMESTAMP.search(head)
            started = _epoch(stamp[1]) if stamp else None
            if not branch_maker.could_hold(started or 0.0, written, born_times):
                return None
            return head + handle.read()
    except OSError:
        return None


def _is_of_agent(data: bytes, agent_root: Path) -> bool:
    """記録が、このエージェントの folder の下で動いた session の物か。"""
    return any(
        session_scope.tier_of_folder(agent_root, found[1].decode("utf-8", errors="replace")) is not None
        for found in session_views.CWD_PATTERN.finditer(data)
    )


def _creating_calls(data: bytes, born_times: list[int]) -> list[tuple[float, frozenset[str]]]:
    """記録の中身から、作る命令の (時刻, 作る名前)。数えるのは Bash の道具の入力だけで、会話の文と道具の結果は読まない。"""
    calls: list[tuple[float, frozenset[str]]] = []
    for line in _bash_lines(data):
        stamp = TIMESTAMP.search(line)
        if stamp is None:
            continue
        at = _epoch(stamp[1])
        if at is None or not branch_maker.could_make(at, born_times) or not any(mark in line for mark in CREATING_MARKS):
            continue
        try:
            row = json.loads(line)
        except ValueError:
            continue
        if row.get("type") != "assistant":
            continue
        for block in (row.get("message") or {}).get("content") or []:
            if block.get("type") != "tool_use" or block.get("name") != "Bash":
                continue
            names = branch_maker.created_names(str((block.get("input") or {}).get("command") or ""))
            if names:
                calls.append((at, frozenset(names)))
    return calls


def _bash_lines(data: bytes) -> Iterator[bytes]:
    """記録の中身のうち、`BASH_MARK` を持つ行。"""
    at = data.find(BASH_MARK)
    while at >= 0:
        start = data.rfind(b"\n", 0, at) + 1
        end = data.find(b"\n", at)
        yield data[start : end if end >= 0 else len(data)]
        at = data.find(BASH_MARK, end) if end >= 0 else -1


def _epoch(stamp: bytes) -> float | None:
    try:
        return datetime.fromisoformat(stamp.decode().replace("Z", "+00:00")).timestamp()
    except ValueError:
        return None


def _text(path: str) -> str:
    try:
        with open(path, encoding="utf-8", errors="replace") as handle:
            return handle.read()
    except OSError:
        return ""
