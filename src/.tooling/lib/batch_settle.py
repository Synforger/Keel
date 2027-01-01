"""Decides which branches of a batch land: which are refused before merging, how a red batch is halved, and when two
halves that are green by themselves are red together. Called by `work/land_batch.py`.

Pure: git, gh and pr-land are reached only through the `Line` the caller hands in. Tests: tests/test-land-batch.sh
"""

from __future__ import annotations

import hashlib
from collections.abc import Callable
from dataclasses import dataclass
from typing import Protocol

IN = "in"
OUT = "out"
LEFT = "left"

GREEN = "green"
RED = "red"
UNKNOWN = "unknown"

SHORT_LENGTH = 7
KEY_LENGTH = 8


@dataclass(frozen=True)
class Entry:
    """A branch and the commit that was read on it, as the caller wrote them."""

    branch: str
    commit: str


@dataclass(frozen=True)
class Facts:
    """What the clone says about one entry. An empty string is something that does not exist."""

    sha: str
    title: str = ""
    is_in_base: bool = False
    local_tip: str = ""
    remote_tip: str = ""
    is_remote_read: bool = True  # origin's branch holds nothing past the read commit
    expectation_reason: str = ""


@dataclass(frozen=True)
class Member:
    """An entry that may go into a batch: the full sha of its read commit and that commit's subject."""

    entry: Entry
    sha: str
    title: str


@dataclass(frozen=True)
class Published:
    """A batch built on `base_head`. `number` and `head` are empty when nothing was left to send."""

    members: tuple[Member, ...]
    dropped: tuple[tuple[Member, str], ...]
    present: tuple[Member, ...]  # found in the base while building
    base_head: str
    head: str = ""
    number: str = ""


class Line(Protocol):
    """The way to the repository: build and send a batch, land it, read how its checks ended."""

    def publish(self, members: tuple[Member, ...]) -> Published: ...

    def land(self, published: Published) -> bool:
        """True when it was merged, False when a check is red. Anything else raises `Stopped`."""
        ...

    def verdict(self, published: Published) -> str: ...


Record = Callable[[Member, str, str], None]


class Stopped(Exception):
    """The run cannot go on, and why. Nothing was judged about the branches that are left."""


class Combined(Exception):
    """Two groups that are each green by themselves and red together."""

    def __init__(self, first: tuple[Member, ...], second: tuple[Member, ...]) -> None:
        super().__init__(f"each green by itself, red together: {names(first)} + {names(second)}")
        self.first = first
        self.second = second


def parse_entry(text: str) -> Entry:
    """`<branch>@<commit>`. Raises ValueError on anything else."""
    branch, _, commit = text.strip().rpartition("@")
    if not branch or not commit or branch.startswith("-") or commit.startswith("-") or len(text.split()) != 1:
        raise ValueError(f"not <branch>@<commit>: {text.strip()!r}")
    return Entry(branch, commit)


def parse_entries(lines: list[str]) -> list[Entry]:
    """One entry a line; empty lines and lines that begin with `#` are skipped. A branch may be named once."""
    entries = [parse_entry(line) for line in lines if line.strip() and not line.strip().startswith("#")]
    seen: set[str] = set()
    for entry in entries:
        if entry.branch in seen:
            raise ValueError(f"{entry.branch} is named twice")
        seen.add(entry.branch)
    return entries


def batch_key(base: str, entries: list[Entry]) -> str:
    """The name one command's batches share, so that a later run of the same command finds them again."""
    words = [base, *sorted(f"{entry.branch}@{entry.commit}" for entry in entries)]
    return hashlib.sha256("\n".join(words).encode()).hexdigest()[:KEY_LENGTH]


def names(members: tuple[Member, ...]) -> str:
    return ", ".join(member.entry.branch for member in members)


def refusal(facts: Facts) -> str | None:
    """Why an entry that is not in the base yet stays out of the batch, or None."""
    if not facts.sha:
        return "the read commit is not in this clone"
    tip = facts.local_tip or facts.remote_tip
    if not tip:
        return "there is no such branch here or on origin"
    if tip != facts.sha:
        return f"the head of the branch is {tip[:SHORT_LENGTH]}, not the read commit"
    if not facts.is_remote_read:
        return f"origin's branch is at {facts.remote_tip[:SHORT_LENGTH]}, with commits past the read commit"
    return facts.expectation_reason or None


def halves(members: tuple[Member, ...]) -> tuple[tuple[Member, ...], tuple[Member, ...]]:
    """The two halves in order; the first takes the odd one."""
    middle = (len(members) + 1) // 2
    return members[:middle], members[middle:]


def settle(line: Line, members: tuple[Member, ...], record: Record) -> None:
    """Lands the members as one batch, and halves a red one until the red branches are alone."""
    whole = line.publish(members)
    if not _land(line, whole, record):
        _split(line, whole, record)


def _land(line: Line, published: Published, record: Record) -> bool:
    """Writes down what building found and lands the rest. False when the checks are red."""
    for member, reason in published.dropped:
        record(member, OUT, reason)
    for member in published.present:
        record(member, IN, "already in the base")
    if not published.members:
        return True
    if not line.land(published):
        return False
    for member in published.members:
        record(member, IN, f"#{published.number}")
    return True


def _split(line: Line, red: Published, record: Record) -> None:
    """`red` is known to be red by itself: halve it and send both halves to the checks at the same time."""
    if len(red.members) == 1:
        record(red.members[0], OUT, f"checks are red on #{red.number} (base {red.base_head[:SHORT_LENGTH]})")
        return
    first_members, second_members = halves(red.members)
    first = line.publish(first_members)
    second = line.publish(second_members)
    if _land(line, first, record):
        moved = line.publish(second_members)  # on the base that now holds the first half
        if _land(line, moved, record):
            return
        covered = set(moved.members) <= set(second.members)
        if first.members and covered and line.verdict(second) == GREEN:
            raise Combined(first.members, moved.members)
        _split(line, moved, record)
        return
    is_second_in = _land(line, second, record)
    _split(line, first, record)
    if not is_second_in:
        _split(line, second, record)
