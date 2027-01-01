#!/usr/bin/env python3
"""Lands several finished branches with one run of the checks. Run it inside the clone whose branches they are.

    land_batch.py --base <branch> [--list <file>] [--dry-run] [<branch>@<commit> ...]

Each entry names a branch and the commit that was read on it; `--list` takes a file of them, one a line. The read
commits are merged on the head of the base, one merge commit each, into one pull request, and `pr-land.sh --merge`
next to this file waits for its checks and merges it. A branch that conflicts, whose head is not the read commit, or
a fix that changes an existing test's expectation without saying why stays out. A red batch is halved until the red
branches are alone; two halves that are green by themselves and red together are named and the run stops.

A run that was cut off is carried on by the same command: what is in the base counts as landed, and the pull requests
still open are used again. `--dry-run` only merges and says the result; it pushes and opens nothing.

Exit 0 = every branch is in, 1 = some are not (one line each says why), 2 = the command is wrong.
"""

from __future__ import annotations

import argparse
import signal
import subprocess
import sys
from pathlib import Path
from types import FrameType

sys.path.insert(0, str(Path(__file__).resolve().parent.parent / "lib"))

from batch_settle import (IN, LEFT, OUT, SHORT_LENGTH, Combined, Entry, Member, Stopped, batch_key, names,  # noqa: E402
                          parse_entries, refusal, settle)
from batch_store import BatchStore  # noqa: E402

PR_LAND = Path(__file__).resolve().parent / "pr-land.sh"

Results = dict[Entry, tuple[str, str]]


def say(text: str) -> None:
    print(f"land-batch: {text}", flush=True)


def read_command(words: list[str]) -> tuple[argparse.Namespace, list[Entry]]:
    """The options and the entries. Exits with 2 on a wrong command."""
    parser = argparse.ArgumentParser(prog="land_batch.py", description="Land several branches with one check run.")
    parser.add_argument("--base", required=True, help="the branch they go into")
    parser.add_argument("--list", type=Path, help="a file with one <branch>@<commit> a line")
    parser.add_argument("--dry-run", action="store_true", help="only merge and say the result")
    parser.add_argument("entries", nargs="*", metavar="<branch>@<commit>")
    options = parser.parse_args(words)
    try:
        listed = options.list.read_text(encoding="utf-8").splitlines() if options.list else []
        entries = parse_entries([*listed, *options.entries])
    except (OSError, ValueError) as why:
        parser.error(str(why))
    if not entries:
        parser.error("name at least one <branch>@<commit>")
    return options, entries


def admit(store: BatchStore, entries: list[Entry], results: Results) -> tuple[Member, ...]:
    """The entries that go on to be merged. The rest get their line here."""
    members: list[Member] = []
    for entry in entries:
        facts = store.facts(entry)
        if facts.is_in_base:
            results[entry] = (IN, "already in the base")
        elif reason := refusal(facts):
            results[entry] = (OUT, reason)
        else:
            members.append(Member(entry, facts.sha, facts.title))
    return tuple(members)


def land(store: BatchStore, members: tuple[Member, ...], results: Results) -> None:
    """Lands the members and closes what this command left open. A run that is cut off leaves them for the next one."""

    def record(member: Member, state: str, reason: str) -> None:
        results[member.entry] = (state, reason)

    if members:
        try:
            settle(store, members, record)
        except Combined as together:
            for member in together.second:
                record(member, OUT, f"red together with {names(together.first)}, each green by itself")
            say(f"stopped — {together}")
    try:
        store.close_leftovers()
    except Stopped as why:  # what landed stays landed
        say(f"batch pull requests may be left open — {why}")


def dry_run(store: BatchStore, members: tuple[Member, ...], results: Results) -> None:
    built = store.build(members)
    for member, reason in built.dropped:
        results[member.entry] = (OUT, reason)
    for member in built.members:
        results[member.entry] = (IN, "merges cleanly (dry run: nothing pushed, checks not run)")
    for member in built.present:
        results[member.entry] = (IN, "already in the base")


def report(entries: list[Entry], results: Results) -> int:
    """One line for each entry, in the order they were named."""
    states = []
    for entry in entries:
        state, reason = results.get(entry, (LEFT, "not tried: the run stopped before it"))
        states.append(state)
        say(f"{state:<4} {entry.branch}@{entry.commit[:SHORT_LENGTH]}  {reason}")
    return 0 if all(state == IN for state in states) else 1


def stop_on_signal(number: int, frame: FrameType | None) -> None:
    raise Stopped(f"got {signal.Signals(number).name}")


def main(words: list[str]) -> int:
    options, entries = read_command(words)
    found = subprocess.run(["git", "rev-parse", "--show-toplevel"], capture_output=True, text=True)
    if found.returncode != 0:
        say("run it inside the clone whose branches these are")
        return 2
    for number in (signal.SIGTERM, signal.SIGHUP, signal.SIGINT):
        signal.signal(number, stop_on_signal)
    results: Results = {}
    key = batch_key(options.base, entries)
    with BatchStore(Path(found.stdout.strip()), options.base, key, PR_LAND, say=say) as store:
        try:
            store.fetch()
            members = admit(store, entries, results)
            if options.dry_run:
                dry_run(store, members, results)
            else:
                land(store, members, results)
        except Stopped as why:
            say(f"stopped — {why}")
            say("the same command carries on from here")
            report(entries, results)
            return 1
    return report(entries, results)


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
