"""The git, gh and pr-land side of `work/land_batch.py`: reads what the clone holds, builds a batch in a worktree of
its own, sends it as a pull request and has pr-land wait for its checks and merge it.

gh is called the way pr-land calls it: `PR_LAND_GH`, else `direnv exec . gh` where direnv works, else `gh`.
Tests: tests/test-land-batch.sh
"""

from __future__ import annotations

import json
import os
import shutil
import subprocess
import tempfile
from collections.abc import Callable
from pathlib import Path
from types import TracebackType

from batch_settle import GREEN, RED, SHORT_LENGTH, UNKNOWN, Entry, Facts, Member, Published, Stopped
from expectation_change import FIX_TITLE, stop_reason

BRANCH_HEAD = "feature/land-batch-"
NAME_LENGTH = 10
# The line pr-land prints when it stops on a red check. Every other stop says nothing about the branches.
RED_LINE = "pr-land: stopped — a check failed on #"
STOPPED_LINE = "pr-land: stopped"
# open batch pull requests asked for at once
LISTED_COUNT = 200
# how long to wait for the checks of an earlier batch: pr-land's own limit
CHECKS_LIMIT_S = 900


class BatchStore:
    """One run's way to the repository of the current clone. Use it with `with`: the worktree goes away on leaving."""

    def __init__(self, root: Path, base: str, key: str, pr_land: Path, *, say: Callable[[str], None]) -> None:
        self._root = root
        self._base = base
        self._prefix = f"{BRANCH_HEAD}{key}-"
        self._pr_land = pr_land
        self._say = say
        self._folder: Path | None = None
        self._gh_command: list[str] = []

    def __enter__(self) -> BatchStore:
        return self

    def __exit__(self, kind: type[BaseException] | None, error: BaseException | None,
                 trace: TracebackType | None) -> None:
        self.close()

    def close(self) -> None:
        if self._folder is None:
            return
        self._run(["git", "worktree", "remove", "--force", str(self._folder / "tree")], self._root)
        shutil.rmtree(self._folder, ignore_errors=True)
        self._folder = None

    def fetch(self) -> None:
        self._git("fetch", "-q", "--prune", "origin")
        if not self._commit(f"refs/remotes/origin/{self._base}"):
            raise Stopped(f"origin has no branch {self._base}")

    def facts(self, entry: Entry) -> Facts:
        """What the clone holds about one entry, against the base as last fetched."""
        sha = self._commit(entry.commit)
        if not sha:
            return Facts("")
        base = self._base_head()
        title = self._git("log", "-1", "--format=%s", sha)
        if self._is_ancestor(sha, base):
            return Facts(sha, title, is_in_base=True)
        local = self._commit(f"refs/heads/{entry.branch}")
        remote = self._commit(f"refs/remotes/origin/{entry.branch}")
        return Facts(sha, title, local_tip=local, remote_tip=remote,
                     is_remote_read=not remote or self._is_ancestor(remote, sha),
                     expectation_reason=self._expectation_reason(base, sha))

    def build(self, members: tuple[Member, ...]) -> Published:
        """Merges the members one by one on the head of the base. One that conflicts is left out."""
        self._git("fetch", "-q", "origin", self._base)
        base = self._base_head()
        tree = self._tree(base)
        merged: list[Member] = []
        dropped: list[tuple[Member, str]] = []
        present: list[Member] = []
        for member in members:
            if self._is_ancestor(member.sha, base):
                present.append(member)
                continue
            conflicts = self._merge(tree, member)
            if conflicts:
                dropped.append((member, f"conflicts with the batch in {', '.join(conflicts)}"))
            else:
                merged.append(member)
        head = self._git("rev-parse", "HEAD", cwd=tree) if merged else ""
        return Published(tuple(merged), tuple(dropped), tuple(present), base, head=head)

    def publish(self, members: tuple[Member, ...]) -> Published:
        """Builds the batch, pushes it and opens its pull request, or finds the one an earlier run opened."""
        built = self.build(members)
        if not built.members:
            return built
        branch = f"{self._prefix}{built.head[:NAME_LENGTH]}"
        self._git("push", "-q", "origin", f"{built.head}:refs/heads/{branch}")
        number = self._open_number(branch, built.head) or self._create(branch, built.members)
        self._say(f"#{number} holds {', '.join(member.entry.branch for member in built.members)}")
        return Published(built.members, built.dropped, built.present, built.base_head, head=built.head,
                         number=number)

    def land(self, published: Published) -> bool:
        """Has pr-land wait for the checks and merge. Its output is passed on as it comes."""
        command = ["bash", str(self._pr_land), published.number, "--merge", "--match-head", published.head]
        said: list[str] = []
        with subprocess.Popen(command, cwd=self._root, stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
                              text=True, errors="replace") as running:
            assert running.stdout is not None
            try:
                for line in running.stdout:
                    print(line, end="", flush=True)
                    said.append(line.rstrip("\n"))
            except BaseException:
                running.terminate()  # a run that stops here must not leave a pr-land that merges later
                raise
        if running.returncode == 0:
            return True
        if any(line.startswith(RED_LINE) for line in said):
            return False
        why = next((line for line in reversed(said) if line.startswith(STOPPED_LINE)), "")
        raise Stopped(why or f"pr-land ended with {running.returncode} on #{published.number}")

    def verdict(self, published: Published) -> str:
        """How the checks of a batch that was sent earlier ended. Waits with gh when they still run."""
        limit = int(os.environ.get("PR_LAND_TIMEOUT", CHECKS_LIMIT_S))
        try:
            subprocess.run([*self._gh_words(), "pr", "checks", published.number, "--watch"], cwd=self._root,
                           capture_output=True, timeout=limit)
        except subprocess.TimeoutExpired:
            return UNKNOWN
        asked = self._run([*self._gh_words(), "pr", "checks", published.number, "--json", "bucket"], self._root)
        try:
            buckets = [check["bucket"] for check in json.loads(asked.stdout)]
        except (ValueError, KeyError, TypeError):
            return UNKNOWN
        if "fail" in buckets or "cancel" in buckets:
            return RED
        if "pass" in buckets and "pending" not in buckets:
            return GREEN
        return UNKNOWN

    def close_leftovers(self) -> None:
        """Closes the batch pull requests of this command that did not land, and removes their branches."""
        listed = self._gh("pr", "list", "--state", "open", "--base", self._base, "--limit", str(LISTED_COUNT),
                          "--json", "number,headRefName")
        for shown in json.loads(listed):
            if not shown["headRefName"].startswith(self._prefix):
                continue
            self._gh("pr", "close", str(shown["number"]), "--comment", "Not landed as this batch.")
            self._run(["git", "push", "-q", "origin", "--delete", shown["headRefName"]], self._root)

    def _open_number(self, branch: str, head: str) -> str:
        listed = self._gh("pr", "list", "--head", branch, "--state", "open", "--json", "number,headRefOid")
        return next((str(shown["number"]) for shown in json.loads(listed) if shown["headRefOid"] == head), "")

    def _create(self, branch: str, members: tuple[Member, ...]) -> str:
        count = len(members)
        title = f"chore: land {count} {'branch' if count == 1 else 'branches'} together"
        lines = [f"- `{member.entry.branch}` `{member.sha[:SHORT_LENGTH]}` {member.title}" for member in members]
        body = "\n".join(["Branches checked once and landed together, one merge commit each.", "", *lines, ""])
        with tempfile.NamedTemporaryFile("w", suffix=".md", encoding="utf-8") as file:
            file.write(body)
            file.flush()
            made = self._gh("pr", "create", "--base", self._base, "--head", branch, "--title", title,
                            "--body-file", file.name)
        number = made.strip().rsplit("/", 1)[-1]
        if not number.isdigit():
            raise Stopped(f"gh pr create named no pull request: {made.strip()!r}")
        return number

    def _expectation_reason(self, base: str, sha: str) -> str:
        """pr-land asks this of a pull request titled fix. A batch is not titled so, so each branch is asked here."""
        subjects = self._git("log", "--format=%s", f"{base}..{sha}").splitlines()
        title = next((subject for subject in subjects if FIX_TITLE.match(subject)), "")
        if not title:
            return ""
        body = self._git("log", "--format=%B", f"{base}..{sha}")
        diff = self._git("diff", "--no-color", "--no-ext-diff", f"{base}...{sha}")
        if stop_reason(title, body, diff) is None:
            return ""
        return ("a fix that changes what an existing test expects; say why in a commit message with a line "
                "`Expectation-change: ...`")

    def _tree(self, base: str) -> Path:
        """The run's own worktree, set to `base` with no branch."""
        if self._folder is None:
            self._folder = Path(tempfile.mkdtemp(prefix="land-batch-"))
            self._git("worktree", "add", "-q", "--detach", str(self._folder / "tree"), base)
        tree = self._folder / "tree"
        self._git("checkout", "-q", "--force", "--detach", base, cwd=tree)
        return tree

    def _merge(self, tree: Path, member: Member) -> list[str]:
        """One merge commit. Returns the files in conflict, after taking the merge back."""
        # Dated by what it joins, so that the same branches on the same base make the same commit again: a later run
        # then finds the branch and the pull request it had made.
        stamps = self._git("show", "-s", "--format=%ct", "HEAD", member.sha, cwd=tree).split()
        date = f"{max(int(stamp) for stamp in stamps)} +0000"
        message = f"Merge {member.entry.branch} ({member.sha[:SHORT_LENGTH]})"
        merged = self._run(["git", "-c", "rerere.enabled=false", "merge", "-q", "--no-ff", "-m", message, member.sha],
                           tree, env={**os.environ, "GIT_AUTHOR_DATE": date, "GIT_COMMITTER_DATE": date})
        if merged.returncode == 0:
            return []
        conflicts = self._git("diff", "--name-only", "--diff-filter=U", cwd=tree).splitlines()
        if not conflicts:  # a hook or the setup refused the commit: not the branch's doing
            raise Stopped(f"git merge of {member.entry.branch} failed: {_last_line(merged.stderr or merged.stdout)}")
        self._git("merge", "--abort", cwd=tree)
        return conflicts

    def _base_head(self) -> str:
        return self._git("rev-parse", f"refs/remotes/origin/{self._base}")

    def _commit(self, name: str) -> str:
        found = self._run(["git", "rev-parse", "--verify", "-q", f"{name}^{{commit}}"], self._root)
        return found.stdout.strip() if found.returncode == 0 else ""

    def _is_ancestor(self, commit: str, of: str) -> bool:
        return self._run(["git", "merge-base", "--is-ancestor", commit, of], self._root).returncode == 0

    def _git(self, *words: str, cwd: Path | None = None) -> str:
        done = self._run(["git", *words], cwd or self._root)
        if done.returncode != 0:
            raise Stopped(f"git {words[0]} failed: {_last_line(done.stderr or done.stdout)}")
        return done.stdout.strip()

    def _gh(self, *words: str) -> str:
        done = self._run([*self._gh_words(), *words], self._root)
        if done.returncode != 0:
            raise Stopped(f"gh {words[0]} {words[1]} failed: {_last_line(done.stderr or done.stdout)}")
        return done.stdout

    def _gh_words(self) -> list[str]:
        if not self._gh_command:
            named = os.environ.get("PR_LAND_GH", "").split()
            works = shutil.which("direnv") and self._run(["direnv", "exec", ".", "true"], self._root).returncode == 0
            self._gh_command = named or (["direnv", "exec", ".", "gh"] if works else ["gh"])
        return self._gh_command

    def _run(self, command: list[str], cwd: Path,
             env: dict[str, str] | None = None) -> subprocess.CompletedProcess[str]:
        return subprocess.run(command, cwd=cwd, env=env, capture_output=True, text=True, errors="replace")


def _last_line(text: str) -> str:
    lines = [line.strip() for line in text.splitlines() if line.strip()]
    return lines[-1] if lines else "no message"
