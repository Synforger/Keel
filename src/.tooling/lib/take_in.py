#!/usr/bin/env python3
"""Take the upstream branch into a checkout that many tabs write in, leaving their half-written work as it is.

Called by `lib/claude-launch.py` (the pull before a start), `session-end/close-push.sh` and `distribute/guard-update.sh`,
and typed by an agent whose start says it is behind (`startup/action-policy.txt`).

  python3 .tooling/lib/take_in.py [<repo>] [--fetched]
      fetch, then merge the upstream of the current branch into it; <repo> is the agent's own when not named. `--fetched`
      skips the fetch, for a caller that made its own.
      Exit 0: taken in, or nothing to take in. Exit 1: the checkout is as it was, and the last line says why:
        take-in: fetch-failed: <what git said>
        take-in: merge-refused: <the files in the way, or what git said>
        take-in: merge-conflict: <the files the commits conflict in>

Nothing is stashed and nothing is rebased, so another tab's uncommitted work is never set aside. git refuses the merge
when a file coming in holds uncommitted or untracked work, or when two lines of history have to be merged while
something is staged; a merge of somebody's own that is in progress is left to them; a conflict between commits is undone
with `git merge --abort`.
Tests: tests/test-take-in.sh.
"""

from __future__ import annotations

import argparse
import os
import signal
import subprocess
import sys
from pathlib import Path

FETCH_FAILED = "fetch-failed"
REFUSED = "merge-refused"
CONFLICT = "merge-conflict"


class Left(Exception):
    """The checkout was left as it was: why, and the files in the way or what git said."""

    def __init__(self, why: str, what: str) -> None:
        super().__init__(f"{why}: {what}")


def take_in(repo: Path, *, fetched: bool = False, fetch_timeout_s: float | None = None) -> None:
    """Fetch (unless `fetched`) and merge the upstream. `Left` when the checkout stays as it was; a fetch that runs
    past `fetch_timeout_s` raises `subprocess.TimeoutExpired`."""
    if not fetched:
        _fetch(repo, fetch_timeout_s)
    _merge(repo)


def _fetch(repo: Path, timeout_s: float | None) -> None:
    """`git fetch`, the only part that waits on the network; past the time it is killed with the ssh it started."""
    fetch = subprocess.Popen(["git", "-C", str(repo), "fetch", "--quiet"], stdout=subprocess.DEVNULL,
                             stderr=subprocess.PIPE, text=True, start_new_session=True)
    try:
        _, error = fetch.communicate(timeout=timeout_s)
    except subprocess.TimeoutExpired:
        os.killpg(fetch.pid, signal.SIGKILL)
        fetch.wait()
        raise
    if fetch.returncode != 0:
        raise Left(FETCH_FAILED, _last_line(error))


def _merge(repo: Path) -> None:
    """Merge the upstream commit into the current branch."""
    found = _git(repo, "rev-parse", "-q", "--verify", "@{upstream}^{commit}")
    if found.returncode != 0:
        raise Left(REFUSED, f"no upstream branch ({_last_line(found.stderr)})")
    commit = found.stdout.strip()
    if _git(repo, "merge-base", "--is-ancestor", commit, "HEAD").returncode == 0:
        return
    if _merging(repo):
        # An abort here would throw away what its owner has resolved.
        unmerged = _names(repo, "diff", "--name-only", "--diff-filter=U")
        raise Left(REFUSED, ", ".join(unmerged) or "another merge is in progress")
    # git does not refuse this one: a file deleted but not yet committed is written again by a merge that changes it.
    deleted = set(_names(repo, "ls-files", "--deleted"))
    written = _names(repo, "diff", "--name-only", "--no-renames", "--diff-filter=d", f"HEAD...{commit}")
    if in_the_way := [name for name in written if name in deleted]:
        raise Left(REFUSED, ", ".join(in_the_way))
    done = _git(repo, "merge", "--quiet", "--no-autostash", "--ff", "--no-edit", "--no-overwrite-ignore", commit)
    if done.returncode == 0:
        return
    said = _last_line(done.stderr or done.stdout)
    if _merging(repo) != commit:
        raise Left(REFUSED, ", ".join(_in_the_way(repo, commit)) or said)
    conflicted = _names(repo, "diff", "--name-only", "--diff-filter=U")
    aborted = _git(repo, "merge", "--abort")
    if aborted.returncode != 0:
        raise Left(CONFLICT, f"the merge is left half done, git merge --abort failed: {_last_line(aborted.stderr)}")
    # No conflicted file: the files merged and the commit itself was refused (a hook, no committer name).
    raise Left(CONFLICT, ", ".join(conflicted)) if conflicted else Left(REFUSED, said)


def _in_the_way(repo: Path, commit: str) -> list[str]:
    """The files a refused merge was refused for: those coming in that hold uncommitted or untracked work, else those
    staged (git merges two lines of history only with an empty index)."""
    coming = _names(repo, "diff", "--name-only", "--no-renames", f"HEAD...{commit}")
    staged = _names(repo, "diff", "--name-only", "--no-renames", "--cached", "HEAD")
    held = {*staged, *_names(repo, "diff", "--name-only", "--no-renames"), *_names(repo, "ls-files", "--others")}
    return [name for name in coming if name in held] or staged


def _merging(repo: Path) -> str | None:
    """The commit a merge in progress is bringing in, or None when no merge is in progress."""
    found = _git(repo, "rev-parse", "-q", "--verify", "MERGE_HEAD")
    return found.stdout.strip() if found.returncode == 0 else None


def _names(repo: Path, command: str, *args: str) -> list[str]:
    """The paths a git command lists from the root of the repo, as they are (`-z`: a name outside ASCII is not
    quoted)."""
    done = _git(repo, command, "-z", *args)
    if done.returncode != 0:
        raise Left(REFUSED, f"git {command} failed: {_last_line(done.stderr)}")
    return [name for name in done.stdout.split("\0") if name]


def _git(repo: Path, *args: str) -> subprocess.CompletedProcess[str]:
    return subprocess.run(["git", "-C", str(repo), *args], capture_output=True, text=True, check=False)


def _last_line(text: str) -> str:
    return (text.strip().splitlines() or ["git said nothing"])[-1]


def main() -> int:
    parser = argparse.ArgumentParser(description="Fetch and merge the upstream without stash or rebase.")
    parser.add_argument("repo", nargs="?", type=Path, default=Path(__file__).resolve().parents[2])
    parser.add_argument("--fetched", action="store_true", help="merge only: the caller has fetched")
    args = parser.parse_args()
    # `ls-files` lists below the folder it is run in, so every command runs at the root.
    top = _git(args.repo, "rev-parse", "--show-toplevel")
    try:
        if top.returncode != 0:
            raise Left(REFUSED, _last_line(top.stderr))
        take_in(Path(top.stdout.strip()), fetched=args.fetched)
    except Left as left:
        print(f"take-in: {left}", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
