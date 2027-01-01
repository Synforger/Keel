"""The stand-ins for gh and pr-land of `tests/test-land-batch.sh`, over a bare repository on this machine.

    land_batch_fakes.py gh <gh words ...>
    land_batch_fakes.py land <number> --merge --match-head <sha>

`FAKE_STATE` is the scene's folder, `FAKE_ORIGIN` the bare repository. A head is red when its tree holds a file whose
name begins with `bad`, or both `pair-a` and `pair-b`. A file `cut` in the scene's folder holds the number of the call
to pr-land that stops as a timeout does.
"""

from __future__ import annotations

import json
import os
import subprocess
import sys
from pathlib import Path

STATE = Path(os.environ["FAKE_STATE"])
ORIGIN = os.environ["FAKE_ORIGIN"]


def git(*words: str) -> str:
    return subprocess.run(["git", "--git-dir", ORIGIN, *words], capture_output=True, text=True, check=True).stdout.strip()


def load_pulls() -> list[dict]:
    file = STATE / "pulls.json"
    return json.loads(file.read_text()) if file.is_file() else []


def save_pulls(pulls: list[dict]) -> None:
    (STATE / "pulls.json").write_text(json.dumps(pulls))


def note(kind: str, words: list[str]) -> int:
    """Adds the call to the scene's record and returns how many of its kind there are."""
    with (STATE / kind).open("a") as file:
        file.write(" ".join(words) + "\n")
    return len((STATE / kind).read_text().splitlines())


def is_red(head: str) -> bool:
    files = git("ls-tree", "-r", "--name-only", head).splitlines()
    return any(name.startswith("bad") for name in files) or {"pair-a", "pair-b"} <= set(files)


def option(words: list[str], name: str) -> str:
    return words[words.index(name) + 1] if name in words else ""


def gh(words: list[str]) -> int:
    note("gh-calls", words)
    pulls = load_pulls()
    action = words[1]
    if action == "list":
        shown = [pull for pull in pulls if pull["state"] == "open"]
        if "--head" in words:
            shown = [pull for pull in shown if pull["headRefName"] == option(words, "--head")]
        print(json.dumps(shown))
    elif action == "create":
        branch = option(words, "--head")
        number = len(pulls) + 1
        body = Path(option(words, "--body-file")).read_text()
        pulls.append({"number": number, "headRefName": branch, "headRefOid": git("rev-parse", f"refs/heads/{branch}"),
                      "title": option(words, "--title"), "body": body, "state": "open"})
        save_pulls(pulls)
        print(f"https://github.invalid/owner/repo/pull/{number}")
    elif action == "checks":
        red = is_red(pulls[int(words[2]) - 1]["headRefOid"])
        if "--json" in words:
            print(json.dumps([{"bucket": "fail" if red else "pass"}]))
        return 1 if red else 0
    elif action == "close":
        pulls[int(words[2]) - 1]["state"] = "closed"
        save_pulls(pulls)
    return 0


def land(words: list[str]) -> int:
    call = note("land-calls", words)
    number = words[0]
    pulls = load_pulls()
    pull = pulls[int(number) - 1]
    head = option(words, "--match-head")
    cut = STATE / "cut"
    if cut.is_file() and int(cut.read_text()) == call:
        print(f"pr-land: stopped — the checks on #{number} did not finish in 900s (not merged)", file=sys.stderr)
        return 1
    if head != pull["headRefOid"] or pull["state"] != "open":
        print(f"pr-land: stopped — the head of #{number} is not the named one (not merged)", file=sys.stderr)
        return 1
    if is_red(head):
        print(f"pr-land: stopped — a check failed on #{number}: test after 1s (not merged)", file=sys.stderr)
        return 1
    base = git("rev-parse", "refs/heads/develop")
    tree = git("merge-tree", "--write-tree", base, head)
    merged = git("commit-tree", tree, "-p", base, "-p", head, "-m", f"Merge pull request #{number}")
    git("update-ref", "refs/heads/develop", merged)
    git("update-ref", "-d", f"refs/heads/{pull['headRefName']}")
    pull["state"] = "merged"
    save_pulls(pulls)
    print(f"pr-land: #{number} merged into develop ({merged[:7]})")
    return 0


if __name__ == "__main__":
    sys.exit(gh(sys.argv[2:]) if sys.argv[1] == "gh" else land(sys.argv[2:]))
