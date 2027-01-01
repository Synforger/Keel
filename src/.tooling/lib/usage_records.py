"""使用量の元になる記録を読む: 7 日枠の行、会話の記録の応答ごとの量、会話がどのタブの物か、別の機械の名前と口座の $。

書くのは、会話の記録の行の控え (lib/usage_rows_store.py) だけ。呼ぶのは work/plan_run.py。中身の文は読まず、usage の数と model と時刻とタブの題と応答・session の id だけを取る。
量は model ごとの API の単価で $ に直す (lib/usage_cost.py。単価の表は呼ぶ側が渡す)。
タブが口座を切り替えると、会話の記録は切り替え先の口座の根へ別の session の file として写り、同じ応答が 2 本以上の file に入る。
応答は message の id で 1 回だけ数え、どの file の物にするかは `_home_of` が決める。
読んだ会話からタブとその子孫の分を選ぶ判定 (`uses_of_tabs`) は、`SessionUse` の持ち主のこの file に置く。
同じ process が窓を変えて何度も読む (7 日枠の計画ごと・物差しの窓ごと) ので、会話の記録 1 本の応答の行は、file の更新時刻と大きさが
変わらない間 `_GROUPS_BY_FILE` に覚えて、窓の絞りだけを毎回かける。次の process は disk の控えを読み、版が変わった記録だけを
読み直す。7 日枠の行の file (`load_limit_rows`) は動いているタブが書き足し続けるので、更新時刻と大きさは見ずに、
process の中で最初に読んだ行を使い続け、途中で足された行は次の process で読む。
会話の記録の行の大半は assistant の行でないので、そうでないと言い切れる行は JSON に解析しない (`_may_be_assistant`)。
"""

import json
import math
import os
import subprocess
from bisect import bisect_left
from collections import defaultdict
from dataclasses import dataclass
from datetime import datetime
from pathlib import Path

from client_config import load_client_config
from client_tabs import client_tabs
from record_folders import record_folders
import usage_rows_store
from usage_cost import CACHE_WRITE_FIELDS, TOKEN_FIELDS, PriceTable, message_cost, token_count

AGENT_MARK = "-agents-"
#: 7 日枠の行を「応答の時刻にその session が居た」と読む離れ。実測で当たる行は応答の 5 秒以内に在る (× 12)
LIMIT_ROW_REACH_S = 60
#: 別の機械の $ を聞く命令を差し替える環境変数 (試験が作り物を渡すため)。無ければ lib/client_tabs.py が選ぶ client の `tabs`
PEER_COMMAND_ENV = "USAGE_COST_TABS"
#: 別の機械の答えを待つ秒。実測で 7 日ぶんを聞いて 3 秒 (× 5)
PEER_TIMEOUT_S = 15
#: `tabs usage-cost` が「相手の機械が答えない」で終わる時の終了コード
PEER_UNREACHABLE_EXIT = 3
#: client の設定の path を差し替える環境変数 (試験が作り物を渡すため)。無ければ器の `config/claude-pwa-client/config.json`
CLIENT_CONFIG_ENV = "USAGE_COST_CLIENT_CONFIG"
#: client の設定で、別の機械の名前を鍵に持つ表の名前
CLIENT_PEERS_KEY = "agent_message_peers"

#: 会話の記録 1 本の assistant の行のまとまり (`usage_rows_store.Group`) を、読んだ時の (更新時刻 ns, 大きさ) と一緒に覚える表。
#: process の中だけで生きる
_GROUPS_BY_FILE: dict[str, tuple[tuple[int, int], list[usage_rows_store.Group]]] = {}
#: 7 日枠の行の file の path ごとに、最初に読んだ行を覚える表。process の中だけで生きる
_LIMIT_ROWS: dict[str, list[dict]] = {}


@dataclass(frozen=True)
class SessionUse:
    """会話 1 本の、ある時刻から後の量。"""

    session: str
    account: str
    agent: str
    tab: str
    title: str
    tier: str
    is_child: bool
    answers: int
    cost: float
    unpriced_tokens: int
    cost_by_model: dict[str, float]
    parent_tab: str = ""


@dataclass(frozen=True)
class PeerCost:
    """別の機械の、口座の会話の $。取れなかった時は `usd` が None で、`problem` が理由の 1 句。"""

    usd: float | None
    unpriced_tokens: int = 0
    problem: str = ""


@dataclass(frozen=True)
class PeerChoice:
    """別の機械の名前。決まらない時は `name` が空で、`problem` が理由の 1 句。"""

    name: str
    problem: str = ""


@dataclass(frozen=True)
class _Answer:
    """会話の記録の応答 1 つ。`producer` はその応答を出した session の id で、写した先の file でも変わらない (欄の無い記録は空)。"""

    message_id: str
    at: float
    model: str
    usage: dict
    producer: str


def platform_root() -> str:
    return os.environ.get("AGENT_PLATFORM_ROOT", os.path.expanduser("~/agent-platform"))


def load_limit_rows() -> list[dict]:
    """statusline が書いた 7 日枠の行を返す。file が無いか読めなければ空。1 つの process では最初に読めた行を返し続け、
    後から足された行は返さないので、長く生き続ける process からは呼ばない (返す一覧は呼ぶ側が書き換えてよい写しで、
    行の dict は読むだけにする)。"""
    path = os.path.join(platform_root(), "state", "statusline", "rate-limits.jsonl")
    kept = _LIMIT_ROWS.get(path)
    if kept is not None:
        return list(kept)
    rows: list[dict] = []
    try:
        with open(path, encoding="utf-8") as handle:
            for line in handle:
                try:
                    rows.append(json.loads(line))
                except ValueError:
                    continue
    except OSError:
        return []
    _LIMIT_ROWS[path] = rows
    return list(rows)


def _tab_table() -> dict[str, dict]:
    """会話の id → タブの id・題・階層・子か・親のタブ。client の一覧と結び付きの記録、固定費の記録から作る。

    親のタブは client の一覧 (`parent_id`) と、固定費の記録の子の起動の行 (`parent`) から取る。閉じた子のタブは一覧から
    消えるので、後で単位の実績を数える時は記録の側だけが親を知っている。同じ会話の起動より後の行は親を持たないので、
    前の行の親と子の印を残す。"""
    table: dict[str, dict] = {}
    data = os.path.join(platform_root(), "state", "claude-pwa-client", "data")
    try:
        with open(os.path.join(data, "session_meta.json"), encoding="utf-8") as handle:
            tabs = {tab["id"]: tab for tab in json.load(handle)}
        with open(os.path.join(data, "jsonl_bindings.json"), encoding="utf-8") as handle:
            bindings = json.load(handle)
    except (OSError, ValueError, KeyError, TypeError):
        tabs, bindings = {}, {}
    try:
        with open(os.path.join(platform_root(), "state", "token-usage", "fixed.jsonl"), encoding="utf-8") as handle:
            for line in handle:
                try:
                    row = json.loads(line)
                except ValueError:
                    continue
                if row.get("session") and row.get("tab"):
                    earlier = table.get(row["session"], {})
                    table[row["session"]] = {"tab": row["tab"], "tier": row.get("tier") or "",
                                             "child": bool(row.get("child") or earlier.get("child")),
                                             "parent": row.get("parent") or earlier.get("parent") or ""}
    except OSError:
        pass
    for tab_id, bind in bindings.items():
        path = bind.get("jsonl_path") if isinstance(bind, dict) else None
        if path:
            table.setdefault(os.path.basename(path)[: -len(".jsonl")], {})["tab"] = tab_id
    for entry in table.values():
        tab = tabs.get(entry.get("tab", ""), {})
        entry.setdefault("tier", tab.get("tier") or "")
        entry["title"] = tab.get("title") or ""
        entry["child"] = bool(entry.get("child") or tab.get("child"))
        entry["parent"] = entry.get("parent") or tab.get("parent_id") or ""
    return table


def _agent_of(project_folder: str) -> str:
    """口座の記録の folder の名前 (`-Users-…-agents-<agent>…`) から agent の名前を取る。当たらなければ other。"""
    if AGENT_MARK not in project_folder:
        return "other"
    return project_folder.split(AGENT_MARK, 1)[1].split("-", 1)[0] or "other"


def _account_of(path: str, account_roots: dict[str, str]) -> str:
    """会話の記録の path が、どの口座の記録の根の下に在るかを返す。どの根にも入らなければ空。"""
    for account, root in account_roots.items():
        if path.startswith(os.path.join(os.path.expanduser(root), "")):
            return account
    return ""


def load_session_uses(
    since: float, prices: PriceTable, until: float | None = None, account_roots: dict[str, str] | None = None
) -> list[SessionUse]:
    """全部の口座の会話の記録から、`since` から `until` (epoch 秒。無ければ今) までの応答の $ を会話ごとに返す。
    単価の表に無い model の応答は $ に入れず、その token の数を `unpriced_tokens` に数える。

    口座は記録の根で決まる (`account_roots` は 口座 → 根の folder。folder の名前では分けられない)。
    口座どうしが 1 つの記録の folder を分け合う (link で同じ実体を指す) 時は、根では決まらないので、応答ごとに `_account_among`
    で決め、口座を移った会話は口座ごとに 1 件ずつ返す。2 本以上の file が持つ応答は 1 本にだけ数え、写しの応答しか無い
    file は会話に数えない。
    """
    usage_rows_store.remove_expired(platform_root())
    table = _tab_table()
    roots = account_roots or {}
    records: dict[str, list[_Answer]] = {}
    for path in sorted(str(record) for folder in record_folders(Path.home()) for record in folder.glob("*/*.jsonl")):
        if os.path.getmtime(path) >= since:
            records[path] = _answers(path, since, until)
    homes = _homes(records, roots)
    sharing = _sharing_accounts(roots)
    places = _session_places({_session_of(path) for path in records}) if sharing else {}
    uses: list[SessionUse] = []
    for path, answers in records.items():
        mine = [answer for answer in answers if homes.get(answer.message_id, path) == path]
        if not mine:
            continue
        session = _session_of(path)
        entry = table.get(session, {})
        rooted = _account_of(path, roots)
        by_account: dict[str, list[_Answer]] = defaultdict(list)
        # 応答は 1 回の呼びで数十万になるので、分け合う口座の行は会話ごとに 1 回だけ選ぶ
        shared_rows = [row for row in places.get(session, []) if row[1] in sharing]
        for answer in mine:
            by_account[_account_among(sharing, rooted, shared_rows, answer.at)].append(answer)
        for account, part in by_account.items():
            cost, unpriced_tokens, cost_by_model = _priced(part, prices)
            uses.append(
                SessionUse(
                    session=session,
                    account=account,
                    agent=_agent_of(os.path.basename(os.path.dirname(path))),
                    tab=entry.get("tab", ""),
                    title=entry.get("title", ""),
                    tier=entry.get("tier", ""),
                    is_child=bool(entry.get("child")),
                    answers=len(part),
                    cost=cost,
                    unpriced_tokens=unpriced_tokens,
                    cost_by_model=cost_by_model,
                    parent_tab=entry.get("parent", ""),
                )
            )
    return uses


def _sharing_accounts(account_roots: dict[str, str]) -> set[str]:
    """記録の folder を、ほかの口座と 1 つの実体で分け合っている口座の名前。"""
    holders: dict[str, set[str]] = defaultdict(set)
    for account, root in account_roots.items():
        folder = os.path.join(os.path.expanduser(root), "projects")
        if os.path.isdir(folder):
            holders[os.path.realpath(folder)].add(account)
    return {account for accounts in holders.values() if len(accounts) > 1 for account in accounts}


def _account_among(sharing: set[str], rooted: str, shared_rows: list[tuple[float, str]], at: float) -> str:
    """応答 1 つの口座。`rooted` は記録の根の口座で、分け合っていない口座ならそれに決まる。

    分け合う口座は、`shared_rows` (その会話の 7 日枠の行のうち分け合う口座の物。時刻の順) で時刻 `at` に一番近い物の口座にする。
    行の無い会話 (端末の画面を持たない呼び出しは行を書かない) は口座を言う記録が無いので、folder の実体を持つ口座に数える。
    """
    if rooted not in sharing:
        return rooted
    return _nearest_account([shared_rows], at, math.inf) or rooted


def client_peer() -> PeerChoice:
    """client の設定 (`agent_message_peers` の鍵が別の機械の名前) から、相手の機械を 1 つに決める。
    鍵がちょうど 1 つならそれ。0 個・2 個以上・設定が読めない時は決めずに、理由を返す。"""
    config = load_client_config(CLIENT_CONFIG_ENV)
    if config is None:
        return PeerChoice("", "client の設定を読めない")
    peers = config.get(CLIENT_PEERS_KEY)
    if not isinstance(peers, dict) or not peers:
        return PeerChoice("", f"client の設定に {CLIENT_PEERS_KEY} が無い")
    if len(peers) > 1:
        return PeerChoice("", f"client の設定の {CLIENT_PEERS_KEY} が {len(peers)} 個ある (設定の peer で選ぶ)")
    return PeerChoice(next(iter(peers)))


def load_peer_cost(peer: str, account: str, since: float) -> PeerCost:
    """別の機械 `peer` の、口座 `account` の `since` (epoch 秒) から今までの会話の $ を、client の `tabs usage-cost` で聞く。"""
    command = client_tabs(PEER_COMMAND_ENV)
    if command is None:
        return PeerCost(None, problem="tabs の命令が無い")
    asked = [command, "usage-cost", "--peer", peer, "--account", account, "--since", str(max(int(since), 0))]
    try:
        done = subprocess.run(asked, capture_output=True, text=True, timeout=PEER_TIMEOUT_S, check=False)
    except subprocess.TimeoutExpired:
        return PeerCost(None, problem=f"{peer} が {PEER_TIMEOUT_S} 秒で答えない")
    except OSError:
        return PeerCost(None, problem="tabs の命令を動かせない")
    if done.returncode == PEER_UNREACHABLE_EXIT:
        return PeerCost(None, problem=f"{peer} に届かない")
    if done.returncode != 0:
        said = (done.stderr.strip().splitlines() or ["理由の出力なし"])[-1].removeprefix("tabs: ")
        return PeerCost(None, problem=f"tabs が {done.returncode} で終わった: {said}")
    try:
        answer = json.loads(done.stdout)
        return PeerCost(float(answer["usd"]), int(answer.get("unpriced_tokens") or 0))
    except (ValueError, KeyError, TypeError, AttributeError):
        return PeerCost(None, problem="tabs の答えが usd を持つ JSON でない")


def uses_of_tabs(uses: list[SessionUse], tabs: list[str]) -> list[SessionUse]:
    """名指したタブと、その子・子の子…のタブの会話を、渡された順のまま返す。
    子は会話の `parent_tab` でたどるので、`uses` に会話が 1 本も無いタブより下はたどれない。"""
    family = {tab for tab in tabs if tab}
    while True:
        children = {item.tab for item in uses if item.tab and item.parent_tab in family} - family
        if not children:
            return [item for item in uses if item.tab in family or item.parent_tab in family]
        family |= children


def _answers(path: str, since: float, until: float | None) -> list[_Answer]:
    """会話の記録 1 本の、`since` から `until` までの応答。同じ応答の行が何本在っても 1 つ。読めない file は空。"""
    answers: list[_Answer] = []
    seen: set[str | None] = set()
    for message_id, model, usage, producer, stamps in _groups_of(path):
        if message_id in seen:
            continue
        at = next((stamp for stamp in stamps if stamp >= since and (until is None or stamp < until)), None)
        if at is None:
            continue
        seen.add(message_id)
        answers.append(_Answer(message_id or "", at, model, usage, producer))
    return answers


def _groups_of(path: str) -> list[usage_rows_store.Group]:
    """会話の記録 1 本の assistant の行を、file の順のまま、時刻だけが違って続く行を 1 つにまとめて返す。
    更新時刻と大きさが前に読んだ時と同じなら、記録を開かずに、覚えた物か disk の控えを返す。読めない file は空 (覚えない)。"""
    try:
        info = os.stat(path)
    except OSError:
        return []
    version = (info.st_mtime_ns, info.st_size)
    kept = _GROUPS_BY_FILE.get(path)
    if kept is not None and kept[0] == version:
        return kept[1]
    record = os.path.realpath(path)
    groups = usage_rows_store.load(platform_root(), record, version)
    if groups is None:
        groups = _read_groups(path)
        if groups is None:
            return []
        # 版は読む前に取った物なので、読む間に伸びた記録は次に版が合わず、読み直される
        usage_rows_store.save(platform_root(), record, version, groups)
    _GROUPS_BY_FILE[path] = (version, groups)
    return groups


def _read_groups(path: str) -> list[usage_rows_store.Group] | None:
    """会話の記録を読んで行のまとまりにする。読めない file は None。"""
    groups: list[usage_rows_store.Group] = []
    try:
        with open(path, "rb") as handle:
            for line in handle:
                if not _may_be_assistant(line):
                    continue
                try:
                    row = json.loads(line)
                except ValueError:
                    continue
                message = row.get("message") or {}
                if row.get("type") != "assistant":
                    continue
                head = [message.get("id"), message.get("model") or "", _priced_fields(message.get("usage") or {}), row.get("session_id") or ""]
                stamp = _epoch(row.get("timestamp"))
                if groups and groups[-1][:4] == head:
                    groups[-1][4].append(stamp)
                else:
                    groups.append([*head, [stamp]])
    except OSError:
        return None
    return groups


def _may_be_assistant(line: bytes) -> bool:
    """会話の記録の 1 行が assistant の行かも知れないか。False は「絶対に違う」の時だけ。

    JSON の文字列 "assistant" は、そのまま書くか、英字のどれかを `\\u006x`・`\\u007x` に逃がして書くかの 2 つしか無い。
    欄の名前との間の空白や欄の順には頼らない。飛ばす行を文字に直さずに済むように、bytes のまま見る。
    """
    return b'"assistant"' in line or b"\\u006" in line or b"\\u007" in line


def _priced_fields(usage: dict) -> dict:
    """`usage` のうち $ と token の数に読まれる欄だけ (= 覚える量を減らす。`message_cost`・`token_count` の答えは変わらない)。"""
    kept = {field: usage[field] for field in TOKEN_FIELDS if field in usage}
    breakdown = usage.get("cache_creation")
    if isinstance(breakdown, dict):
        kept["cache_creation"] = {field: breakdown[field] for field in CACHE_WRITE_FIELDS if field in breakdown}
    return kept


def _priced(answers: list[_Answer], prices: PriceTable) -> tuple[float, int, dict[str, float]]:
    """応答の $ の和・単価の無い model の token の数・model ごとの $。"""
    cost = 0.0
    unpriced_tokens = 0
    cost_by_model: dict[str, float] = {}
    for answer in answers:
        priced = message_cost(answer.usage, answer.model, prices)
        if priced is None:
            unpriced_tokens += token_count(answer.usage)
        else:
            cost += priced
            if priced:
                cost_by_model[answer.model] = cost_by_model.get(answer.model, 0.0) + priced
    return cost, unpriced_tokens, cost_by_model


def _homes(records: dict[str, list[_Answer]], roots: dict[str, str]) -> dict[str, str]:
    """2 本以上の file が持つ応答の id → その応答を数える file。id の無い応答は入れない。"""
    holders: dict[str, list[str]] = defaultdict(list)
    copies: dict[str, _Answer] = {}
    for path, answers in records.items():
        for answer in answers:
            if answer.message_id:
                holders[answer.message_id].append(path)
                copies[answer.message_id] = answer
    shared = {key: paths for key, paths in holders.items() if len(paths) > 1}
    if not shared:
        return {}
    born = {path: _born(path) for paths in shared.values() for path in paths}
    accounts = {path: _account_of(path, roots) for path in born}
    places = _session_places({_session_of(path) for path in born} | {copies[key].producer for key in shared})
    return {key: _home_of(copies[key], sorted(paths, key=lambda path: (born[path], path)), accounts, places)
            for key, paths in shared.items()}


def _home_of(answer: _Answer, paths: list[str], accounts: dict[str, str], places: dict[str, list[tuple[float, str]]]) -> str:
    """同じ応答を持つ file (`paths` は先に作られた順) のうち、その応答を数える 1 本。

    元の file は、応答を出した session の file で、それが無ければ一番先に作られた file。口座が分かれる時は、応答の時刻に
    この会話の session が居た口座 (7 日枠の行) の file を選び、行で決められなければ元の file の口座にする。
    その口座の中では元の file、無ければ一番先に作られた file。
    """
    original = next((path for path in paths if _session_of(path) == answer.producer), paths[0])
    account = accounts[original]
    held = {accounts[path] for path in paths}
    if len(held) > 1:
        there = _account_at(places, {answer.producer, *(_session_of(path) for path in paths)}, answer.at)
        if there in held:
            account = there
    return original if accounts[original] == account else next(path for path in paths if accounts[path] == account)


def _session_places(sessions: set[str]) -> dict[str, list[tuple[float, str]]]:
    """`sessions` の session ごとの、7 日枠の行の (時刻, 口座) を時刻の順に。"""
    places: dict[str, list[tuple[float, str]]] = defaultdict(list)
    for row in load_limit_rows():
        if row.get("session_id") in sessions and row.get("account_id"):
            places[row["session_id"]].append((float(row.get("timestamp") or 0), row["account_id"]))
    for rows in places.values():
        rows.sort()
    return places


def _account_at(places: dict[str, list[tuple[float, str]]], sessions: set[str], at: float) -> str:
    """`sessions` のどれかが時刻 `at` に居た口座: 時刻が一番近い行の物。`LIMIT_ROW_REACH_S` より近い行が無ければ空。"""
    return _nearest_account([places.get(session, []) for session in sessions], at, LIMIT_ROW_REACH_S)


def _nearest_account(rows_by_session: list[list[tuple[float, str]]], at: float, reach: float) -> str:
    """会話ごとの (時刻, 口座) の行 (時刻の順) のうち、`at` に一番近い物の口座。`reach` 秒より離れた行しか無ければ空。"""
    near: list[tuple[float, str]] = []
    for rows in rows_by_session:
        index = bisect_left(rows, (at, ""))
        near.extend((abs(stamp - at), account) for stamp, account in rows[max(index - 1, 0):index + 1])
    distance, account = min(near, default=(0.0, ""))
    return account if distance <= reach else ""


def _session_of(path: str) -> str:
    return os.path.basename(path)[: -len(".jsonl")]


def _born(path: str) -> float:
    """file が作られた時刻。その欄の無い OS では最後に書かれた時刻。"""
    info = os.stat(path)
    return getattr(info, "st_birthtime", info.st_mtime)


def _epoch(stamp: str | None) -> float:
    if not stamp:
        return 0.0
    try:
        return datetime.fromisoformat(stamp.replace("Z", "+00:00")).timestamp()
    except ValueError:
        return 0.0
