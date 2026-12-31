"""残り物の branch を作った段の判定: Bash の命令が何を作るか、どの命令が作ったか、残り物をその段に出すか。

呼ぶのは lib/branch_maker_store.py (記録の読み) と work/plan_run.py (片付けの検査)。file・状態・外の命令に触らず、渡された値だけで決める。
試験 = tests/test-branch-maker.sh。
"""

import itertools
import os
import re
from bisect import bisect_right
from dataclasses import dataclass, replace

from repo_leftovers import Leftover
from shell_segments import segments, without_text

#: 命令を打ってから branch が出来るまでの上限の秒。Bash の道具が前で待てる上限で、これより前の命令は作った命令に数えない
#: (実測の今ある branch では 9 秒以内)
MADE_WITHIN_S = 600
#: reflog の時刻は秒で切り捨てなので、ms まで持つ命令の時刻が後に見える分
CLOCK_SLACK_S = 1
UNKNOWN_MAKER = "作った段は不明"
#: 作った段がある物の kind。stash・書きかけ・detached は repo の持ち主の段の物
MADE_KINDS = ("branch", "worktree", "pr")

#: 段の頭に立って、命令の語を後ろへずらす語
SHELL_WORDS = frozenset({"do", "then", "else", "elif", "if", "while", "until", "time", "!", "{", "export"})
#: git の後ろ、下位の命令の前に立つ、値を 1 つ取る指定
GIT_VALUE_OPTIONS = frozenset({"-C", "-c", "--git-dir", "--work-tree", "--namespace"})
#: `git branch <名>` が branch を作る時に付けてよい指定。ほかの指定 (削除・一覧・改名) があれば作らない
BRANCH_CREATE_FLAGS = frozenset({"-f", "--force", "-q", "--quiet", "-t", "--track", "--no-track", "--create-reflog"})
ASSIGNMENT = re.compile(r"([A-Za-z_]\w*)=(.*)", re.DOTALL)
VARIABLE = re.compile(r"\$(?:\{([A-Za-z_]\w*)\}|([A-Za-z_]\w*))")
REDIRECT = re.compile(r"\d*(?:>>|>|<|&>)(.*)")
RENAMED = re.compile(r"Branch: renamed refs/heads/(\S+) to ")
CREATED_MESSAGE = "branch: Created from"


@dataclass(frozen=True)
class Birth:
    """branch 1 本の生まれ: 作った時刻 (epoch 秒) と、作った命令が使い得た名前。"""

    born: int
    names: frozenset[str]


@dataclass(frozen=True)
class Creation:
    """会話の記録の Bash の呼び 1 回のうち、branch か worktree を作る物。"""

    at: float
    session: str
    names: frozenset[str]


def birth_of(reflog: str, branch: str, folders: set[str]) -> Birth | None:
    """branch の reflog の中身から生まれを読む。名前は今の名・改名の前の名・その branch の worktree の folder の名 (`folders`)。

    1 行目が作った記録でない reflog (古い行が期限で消えた・clone や fetch で来た) は None。
    """
    lines = reflog.splitlines()
    if not lines:
        return None
    head, _, message = lines[0].partition("\t")
    words = head.split()
    if not message.startswith(CREATED_MESSAGE) or len(words) < 2 or not words[-2].isdigit():
        return None
    former = {found[1] for line in lines[1:] if (found := RENAMED.search(line))}
    return Birth(int(words[-2]), frozenset({branch, *former, *folders}))


def could_make(at: float, born_times: list[int]) -> bool:
    """時刻 `at` の命令が、`born_times` (昇順) のどれかを作れたか。"""
    index = bisect_right(born_times, at - CLOCK_SLACK_S)
    return index < len(born_times) and born_times[index] - MADE_WITHIN_S <= at


def could_hold(started: float, written: float, born_times: list[int]) -> bool:
    """`started` に書き始めて `written` に最後に書かれた会話の記録が、`born_times` (昇順) のどれかを作った命令を持ち得るか。"""
    index = bisect_right(born_times, started - CLOCK_SLACK_S)
    return index < len(born_times) and born_times[index] <= written + MADE_WITHIN_S


def maker_sessions(birth: Birth, creations: list[Creation]) -> list[str]:
    """`birth` の branch を作った命令の session。出来る前の一番近い命令の物で、同じ時刻の物 (= 会話の記録の写し) があれば全部。"""
    near = [
        creation
        for creation in creations
        if birth.born - MADE_WITHIN_S <= creation.at < birth.born + CLOCK_SLACK_S and creation.names & birth.names
    ]
    if not near:
        return []
    latest = max(creation.at for creation in near)
    return [creation.session for creation in near if creation.at == latest]


def for_tier(items: list[Leftover], is_owned: bool, makers: dict[str, str], tier: str) -> tuple[list[Leftover], int]:
    """repo 1 つの残り物を、(`tier` の締めに出す物, 持ち主の段なのに外した件数) にする。

    `makers` は branch → 作った段 (分かった物だけ)、`is_owned` は `tier` が repo の持ち主か。
    作った段が分かる物はその段だけに、分からない物は持ち主の段に `UNKNOWN_MAKER` を添えて出す。
    """
    shown: list[Leftover] = []
    skipped_count = 0
    for item in items:
        # PR を読めなかった行は head の branch を持たない。読みに行った段に必ず出す
        if item.kind == "pr" and not item.branch:
            shown.append(item)
            continue
        maker = makers.get(item.branch) if item.kind in MADE_KINDS else None
        if maker == tier:
            shown.append(item)
        elif is_owned and maker is not None:
            skipped_count += 1
        elif is_owned:
            shown.append(replace(item, detail=f"{item.detail}・{UNKNOWN_MAKER}") if item.kind in MADE_KINDS else item)
    return shown, skipped_count


def created_names(command: str) -> set[str]:
    """Bash の命令が新しく作る branch の名と worktree の folder の名。

    `for` の繰り返しと命令の中の代入は値に開く。引用・注釈・heredoc の中の文字は命令でないので数えない。
    """
    found: set[str] = set()
    values: dict[str, list[str]] = {}
    for segment in segments(without_text(command)):
        words = list(itertools.dropwhile(lambda word: word in SHELL_WORDS, _without_redirects(segment)))
        if not words:
            continue
        words[0] = words[0].lstrip("(")
        if words[0] == "for" and len(words) > 3 and words[2] == "in":
            values[words[1]] = [part for word in words[3:] for opened in _opened(word, values) for part in opened.split()]
            continue
        assignments = list(itertools.takewhile(bool, map(ASSIGNMENT.fullmatch, words)))
        if len(assignments) == len(words):
            values.update({name: _opened(value, values) for name, value in (match.groups() for match in assignments)})
            continue
        words = words[len(assignments) :]
        if os.path.basename(words[0]) != "git":
            continue
        for name in _made_by_git(words[1:]):
            found.update(opened.rstrip("/)").strip() for opened in _opened(name, values))
    return found - {""}


def _made_by_git(words: list[str]) -> list[str]:
    """`git` の後ろの語の並びが作る名前 (変数は開く前)。"""
    index = 0
    while index < len(words) and words[index].startswith("-"):
        index += 2 if words[index] in GIT_VALUE_OPTIONS else 1
    command, rest = words[index : index + 1], words[index + 1 :]
    if command == ["worktree"] and rest[:1] == ["add"]:
        return _made_by_worktree_add(rest[1:])
    if command == ["switch"]:
        return _value_of(rest, "cC", ("--create", "--force-create"))
    if command == ["checkout"]:
        return _value_of(rest, "bB", ("--orphan",))
    if command == ["branch"] and {word for word in rest if word.startswith("-")} <= BRANCH_CREATE_FLAGS:
        return [word for word in rest if not word.startswith("-")][:1]
    return []


def _made_by_worktree_add(words: list[str]) -> list[str]:
    """folder の名と、`-b` の branch。`-b` が無ければ 2 つ目の引数 (= その名の branch を手元に作り得る)。"""
    branches: list[str] = []
    positionals: list[str] = []
    rest = iter(words)
    for word in rest:
        if word == "--reason":
            next(rest, None)
        elif _is_short_flag(word, "bB"):
            branches = [next(rest, "")]
        elif not word.startswith("-"):
            positionals.append(word)
    if not positionals:
        return branches
    folder = positionals[0].rstrip("/)").rsplit("/", 1)[-1]
    return [folder, *(branches or positionals[1:2])]


def _value_of(words: list[str], letters: str, long_flags: tuple[str, ...]) -> list[str]:
    """名指した指定のすぐ後ろの語。指定が無ければ空。"""
    for word, value in zip(words, words[1:]):
        if word in long_flags or _is_short_flag(word, letters):
            return [value]
    return []


def _is_short_flag(word: str, letters: str) -> bool:
    """`-b` や、まとめて書いた `-qb` の形で、最後の字が `letters` の 1 つか。"""
    return len(word) > 1 and word[0] == "-" and word[1] != "-" and word[-1] in letters


def _opened(word: str, values: dict[str, list[str]]) -> list[str]:
    """`$name` を、知っている値の全部の組に置き換えた語の並び。知らない変数はそのまま残す。"""
    known = [name for name in dict.fromkeys(braced or bare for braced, bare in VARIABLE.findall(word)) if name in values]
    found: list[str] = []
    for choice in itertools.product(*(values[name] for name in known)):
        table = dict(zip(known, choice))
        found.append(VARIABLE.sub(lambda match: table.get(match[1] or match[2], match[0]), word))
    return found


def _without_redirects(words: list[str]) -> list[str]:
    """向け先 (`2>&1`・`> file`) の語を落とす。"""
    kept: list[str] = []
    rest = iter(words)
    for word in rest:
        match = REDIRECT.match(word)
        if match is None:
            kept.append(word)
        elif not match[1]:
            next(rest, None)
    return kept
