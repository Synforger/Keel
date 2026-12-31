#!/usr/bin/env python3
"""Called by test-ready-units-gate.sh. Gives a throwaway agent, conversation records and Stop payloads to
`hooks/ready_units_gate.py` and checks where it stops the turn and where it passes. The guard's openings are faked and
the marks go to a throwaway folder.

One FAIL line per case off, then one line (count and time of one hook call in ms). The exit code is the count off.
"""
import json
import os
import shutil
import statistics
import subprocess
import sys
import tempfile
import time
from pathlib import Path

SOURCE = Path(__file__).resolve().parents[2]
HOOK = SOURCE / "hooks" / "ready_units_gate.py"
NOTICE = "This message comes from the client"  # the line the fake guard answers as what the client types first
TABLE_HEAD = ["| 作業単位 | 何をする | 体 | 終わり | 待つ | 状態 |", "|---|---|---|---|---|---|"]


def user(text: str) -> dict:
    return {"type": "user", "message": {"role": "user", "content": text}}


def said(text: str) -> dict:
    return {"type": "assistant", "message": {"role": "assistant", "content": [{"type": "text", "text": text}]}}


def tool(name: str = "Read", **call: str) -> dict:
    return {"type": "assistant", "message": {"role": "assistant", "content": [{"type": "tool_use", "name": name, "input": call}]}}


def result() -> dict:
    return {"type": "user", "message": {"role": "user", "content": [{"type": "tool_result", "content": "ok"}]}}


def typed_while_working(text: str) -> dict:
    return {"type": "attachment", "attachment": {"type": "queued_command", "commandMode": "prompt", "prompt": text}}


def row(name: str, what: str = "読みを直す", body: str = "子", wait: str = "—", status: str = "⬜") -> str:
    return f"| {name} | {what} | {body} | 要る | {wait} | {status} |"


class Cases:
    def __init__(self, work: Path) -> None:
        self.work = work
        self.agent = work / "agent"
        self.marks = work / "marks"
        self.fails = 0
        self.count = 0
        self.runs = 0
        self.millis: list[float] = []
        self.printed = ""
        (work / "order.py").write_text(f"print('> {NOTICE}')\n")
        self.clear()

    def clear(self) -> None:
        """Takes away every plan and every mark."""
        shutil.rmtree(self.agent, ignore_errors=True)
        shutil.rmtree(self.marks, ignore_errors=True)
        self.agent.mkdir(parents=True)

    def plan(self, *rows: str, path: str = "plans/p.md", status: str = "in-progress", head: list[str] = TABLE_HEAD) -> None:
        file = self.agent / path
        file.parent.mkdir(parents=True, exist_ok=True)
        file.write_text("\n".join(["---", "title: p", f"status: {status}", "---", "", "# p", "", *head, *rows, ""]))

    def run(self, rows: list[dict] | str | None = None, *, session: str = "s1", active: bool = False, child: bool = False,
            tier: str | None = "normal", raw: str | None = None, state_env: bool = True) -> str:
        if rows is None:
            rows = [user("進めて"), said("済")]
        self.runs += 1
        record = self.work / f"t{self.runs}.jsonl"
        record.write_text(rows if isinstance(rows, str) else "".join(json.dumps(r, ensure_ascii=False) + "\n" for r in rows))
        payload = {"hook_event_name": "Stop", "session_id": session, "transcript_path": str(record), "stop_hook_active": active}
        env = {**os.environ, "AGENT_ROOT": str(self.agent), "AGENT_CHILD": "1" if child else "0",
               "AGENT_PLATFORM_ROOT": str(self.work / "platform"), "CLIENT_OPENINGS_PY": str(self.work / "order.py"),
               "HOME": str(self.work)}
        env.pop("AGENT_TIER", None)
        env.pop("READY_UNITS_STATE_DIR", None)
        env.pop("PWA_SID", None)
        env.pop("ANSWER_ONLY_STATE_DIR", None)
        if tier is not None:
            env["AGENT_TIER"] = tier
        if state_env:
            env["READY_UNITS_STATE_DIR"] = str(self.marks)
        began = time.perf_counter()
        done = subprocess.run([sys.executable, str(HOOK)], input=raw if raw is not None else json.dumps(payload),
                              capture_output=True, text=True, env=env)
        self.millis.append((time.perf_counter() - began) * 1000)
        self.printed = done.stdout
        if done.returncode != 0:
            return f"EXIT {done.returncode}: {done.stderr}"
        if not done.stdout.strip():
            return "pass"
        try:
            return json.loads(done.stdout)["decision"]
        except (ValueError, KeyError):
            return f"ODD {done.stdout}"

    def reason(self) -> str:
        return json.loads(self.printed)["reason"] if self.printed.strip() else ""

    def expect(self, case: str, want: object, got: object) -> None:
        self.count += 1
        if got != want:
            print(f"FAIL {case}: want={want} got={got}")
            self.fails += 1

    def fresh(self, case: str, want: str, *args, **options) -> None:
        """One run with no mark left from the case before."""
        shutil.rmtree(self.marks, ignore_errors=True)
        self.expect(case, want, self.run(*args, **options))


def readiness(cases: Cases) -> None:
    cases.clear()
    cases.plan(row("L1", "機械の CPU の読み", "持ち主のタブ アプリ"))
    cases.fresh("a unit with nothing to wait for stops the turn", "block")
    cases.expect("the reason is the sentence of the shape", "閉じる前に、待ちの無い単位が 1 個残っています: L1 機械の CPU の読み "
                 "(持ち主のタブ アプリ)。今始めるか、持ち主のタブへ頼むか、始めない理由を計画の `状態` に ⏸ (理由) で書く。"
                 "始めた物は ▶ にする。操作者への返事を書いた turn なら、返事は最後にもう一度書く", cases.reason())
    for case, want, rows in [
        ("waits that are all done are ready", "block",
         [row("L1", status="✅"), row("L2", status="✅ (12-29)"), row("L6", wait="L1 (中身: 読み・形)・L2 (中身: 受付)")]),
        ("a wait for a unit not started is not ready", "pass",
         [row("L1", status="⏸ (鍵が要る)"), row("L6", wait="L1 (中身: 読み)")]),
        ("a wait for a unit in progress is not ready", "pass", [row("L1", status="▶"), row("L6", wait="L1 (中身: 読み)")]),
        ("one of two waits undone is not ready", "pass",
         [row("L1", status="✅"), row("L2", status="▶"), row("L6", wait="L1 (中身: a)・L2 (中身: b)")]),
        ("a wait for a name the table does not have is not ready", "pass", [row("L6", wait="L9 (中身: 読み)")]),
        ("units in progress, done and held are silent", "pass",
         [row("L1", status="▶"), row("L2", status="✅"), row("L3", status="⏸ (待て)"), row("L4", status="")]),
        ("a total row is not a unit", "pass", ["| 計 | | | | | ⬜ |"]),
        ("marks written bold are read", "block", [row("**L1**", status="**⬜**")]),
    ]:
        cases.clear()
        cases.plan(*rows)
        cases.fresh(case, want)
    cases.clear()
    cases.plan(row("L1"), status="draft")
    cases.fresh("a plan that is not in progress is silent", "pass")
    cases.clear()
    cases.plan("| L1 | x | 子 | 要る | — |", head=["| 作業単位 | 何をする | 体 | 終わり | 待つ |", "|---|---|---|---|---|"])
    cases.fresh("a table without 状態 is silent", "pass")
    cases.clear()
    cases.plan("| L1 | x | ⬜ |", head=["| 作業単位 | 何をする | 状態 |", "|---|---|---|"])
    cases.fresh("a table without 待つ is silent", "pass")
    cases.clear()
    cases.plan(row("L1"), path="plans/_template.md")
    cases.fresh("a file starting with _ is not a plan", "pass")
    cases.clear()
    cases.plan("| 7 配備 | 頭 (確かめ) | — | ⬜ |", head=["| 単位 | 体 | 待つ | 状態 |", "|---|---|---|---|"])
    cases.fresh("a table without 何をする stops", "block")
    cases.expect("what the unit does comes from the rest of its cell", True, "残っています: 7 配備 (頭 (確かめ))。" in cases.reason())
    cases.clear()
    cases.plan("| U1 | 中身の欄 " + "長" * 200 + " | — | ⬜ |", head=["| 単位 | 中身 | 待つ | 状態 |", "|---|---|---|---|"])
    cases.fresh("a table with 中身 stops", "block")
    cases.expect("中身 is read and cut short, and a unit without 体 has no parentheses", True,
                 "U1 中身の欄 " in cases.reason() and "…。今始めるか" in cases.reason() and "長" * 61 not in cases.reason())
    cases.clear()
    cases.plan(*[row(f"U{n}") for n in range(1, 8)])
    cases.fresh("seven ready units stop", "block")
    reason = cases.reason()
    cases.expect("five are listed and the rest counted", True,
                 "7 個残っています" in reason and "U5 " in reason and "U6 " not in reason and "ほか 2 個" in reason)


def work_files(cases: Cases) -> None:
    cases.clear()
    cases.plan(row("W1"), path="work/1-theme/shape.md")
    cases.fresh("a plan in a folder right under work is read", "block")
    for case, path, status in [("a work file that is not in progress is silent", "work/1-theme/shape.md", "done"),
                               ("a file right under work is not read", "work/shape.md", "in-progress"),
                               ("a file deeper under work is not read", "work/1-theme/sub/shape.md", "in-progress"),
                               ("a work folder starting with _ is not read", "work/_old/shape.md", "in-progress"),
                               ("a work file starting with _ is not read", "work/1-theme/_template.md", "in-progress")]:
        cases.clear()
        cases.plan(row("W1"), path=path, status=status)
        cases.fresh(case, "pass")
    cases.clear()
    cases.plan(row("W1"), path="tiers/a/work/1-theme/shape.md")
    cases.fresh("the work of a tier is read in that tier", "block", tier="tiers/a")
    cases.fresh("the work of a tier is not the root's", "pass")


def tiers(cases: Cases) -> None:
    cases.clear()
    cases.plan(row("A1"), path="tiers/a/plans/p.md")
    cases.plan(row("B1"), path="tiers/a/tiers/b/plans/p.md")
    cases.fresh("the root does not read the plans of a tier", "pass")
    cases.fresh("an unset AGENT_TIER is the root", "pass", tier=None)
    cases.fresh("a tier reads its own plans", "block", tier="tiers/a")
    cases.expect("only its own plans", True, "A1 " in cases.reason() and "B1 " not in cases.reason())
    cases.fresh("a tier that is not there is silent", "pass", tier="tiers/none")
    cases.fresh("a value that is not a tier is silent", "pass", tier="../a")
    cases.plan(row("R1"))
    cases.fresh("the root reads the plans of the root", "block", tier="normal")


def silences(cases: Cases) -> None:
    cases.clear()
    cases.plan(row("L1"))
    ordinary = [user("進めて"), said("済")]
    cases.fresh("a child tab is silent", "pass", child=True)
    cases.fresh("stop_hook_active is silent", "pass", active=True)
    for text in ["これはどうなってる？", "ちょっと待って", "それは保留で。", "何もせず答えて"]:
        cases.fresh(f"the operator's 「{text}」 is silent", "pass", [user(text), tool(), result(), said("答え")])
    pasted = '<pasted_content id="a1">\nwhy? 待って\n</pasted_content>\nこの log を直して'
    cases.fresh("a question inside pasted text is not the operator's", "block", [user(pasted), said("済")])
    cases.fresh("a plain order of the operator stops", "block", [user("進めて"), tool(), result(), said("済")])
    cases.fresh("a question of an earlier turn does not count", "block", [user("どう？"), said("答え"), *ordinary])
    cases.fresh("a question in another tab's message is not the operator's", "block",
                [user(f"{NOTICE}\n<agent-message from=\"AP\" session=\"x\">\n終わりましたか？\n</agent-message>"), said("済")])
    cases.fresh("a question in a client's line without an envelope is not the operator's", "block",
                [user(f"{NOTICE}\n終わりましたか？"), said("済")])
    for text in ["ちょっと待って", "これは何？"]:
        cases.fresh(f"「{text}」 typed while working is silent", "pass",
                    [user("進めて"), tool(), result(), typed_while_working(text), said("答え")])
    cases.fresh("a plain order typed while working stops", "block",
                [user("進めて"), typed_while_working("これも直して"), said("済")])
    cases.fresh("a question typed in an earlier turn does not count", "block",
                [user("進めて"), typed_while_working("待って"), said("答え"), *ordinary])
    cases.fresh("a question arriving while working in another tab's message stops", "block",
                [user("進めて"), typed_while_working(f"{NOTICE}\n<agent-message from=\"AP\">\nどう？\n</agent-message>"),
                 said("済")])
    for case, call in [("the skill session-end", tool("Skill", skill="session-end")),
                       ("a tabs rollover", tool("Bash", command="tabs rollover wait"))]:
        cases.fresh(f"a turn that entered the close by {case} is silent", "pass",
                    [user("締めよう"), call, result(), said("締めました")])
    for case, call in [("the journal", tool("Write", file_path="/a/journal/2026-01-02/session-01.md")),
                       ("a log.md", tool("Edit", file_path="/a/work/12-x/log.md"))]:
        cases.fresh(f"a turn that wrote {case} without entering the close stops", "block",
                    [user("進めて"), call, result(), said("済")])
    cases.fresh("the close of an earlier turn does not count", "block",
                [user("締めよう"), tool("Skill", skill="session-end"), result(), said("済"), *ordinary])
    close = '<session-rollover phase="close">\nused=50\n</session-rollover>'
    cases.fresh("the closing request is silent", "pass", [user(f"{NOTICE}\n{close}"), said("締め")])
    cases.fresh("the closing request without the client's line is silent", "pass", [user(close), tool(), result(), said("締め")])
    cases.fresh("the closing request arriving while working is silent", "pass",
                [user("進めて"), typed_while_working(f"{NOTICE}\n{close}"), said("締め")])
    cases.fresh("an earlier closing request does not count", "block", [user(close), said("締め"), *ordinary])
    cases.fresh("a mention of the closing request in a sentence stops", "block",
                [user('封筒の <session-rollover phase="close"> を読んで進めて'), said("済")])
    cases.fresh("a broken record is silent", "pass", "not json\n{\n\x00\x01")
    cases.fresh("an empty record is silent", "pass", "")
    cases.fresh("a broken payload is silent", "pass", raw="not json")
    cases.fresh("a payload that is not an object is silent", "pass", raw="[1]")
    cases.fresh("a payload without a record is silent", "pass", raw=json.dumps({"session_id": "s1"}))
    cases.fresh("a record that is not there is silent", "pass",
                raw=json.dumps({"session_id": "s1", "transcript_path": "/nonexistent/x.jsonl"}))
    cases.fresh("a payload without a session is silent", "pass",
                raw=json.dumps({"transcript_path": str(cases.work / "t1.jsonl")}))


def held(cases: Cases) -> None:
    """While the tab is told to hold still, a turn that no utterance of the operator is in stays silent too."""
    env = {**os.environ, "AGENT_PLATFORM_ROOT": str(cases.work / "platform")}
    env.pop("PWA_SID", None)
    env.pop("ANSWER_ONLY_STATE_DIR", None)

    def say(prompt: str) -> None:
        payload = {"hook_event_name": "UserPromptSubmit", "session_id": "h1", "prompt": prompt}
        subprocess.run([sys.executable, str(SOURCE / "hooks" / "answer_only_mark.py")], input=json.dumps(payload),
                       text=True, env=env, check=True)

    notified = [user("<task-notification><task-id>b1</task-id></task-notification>"), said("済")]
    cases.clear()
    cases.plan(row("L1"))
    say("待って")
    cases.expect("a held tab is silent in a turn a notice opened", "pass", cases.run(notified, session="h1"))
    say("進めて")
    cases.expect("the next utterance lifts it", "block", cases.run(notified, session="h1"))


def repeats(cases: Cases) -> None:
    cases.clear()
    cases.plan(row("L1"), row("L2"))
    cases.expect("the first time stops", "block", cases.run())
    cases.expect("the same units in the same conversation are silent", "pass", cases.run())
    cases.expect("another conversation is told", "block", cases.run(session="s2"))
    cases.plan(row("L1"), row("L2", status="▶"))
    cases.expect("another set of units is told", "block", cases.run())
    cases.plan(row("L1"), row("L2"))
    cases.expect("the first set is still remembered", "pass", cases.run())
    for file in cases.marks.glob("*.json"):
        marks = json.loads(file.read_text())
        file.write_text(json.dumps({key: at - 31 * 60 for key, at in marks.items()}))
    cases.expect("after 30 minutes it is told again", "block", cases.run())
    for file in cases.marks.glob("*.json"):
        file.write_text("broken")
    cases.expect("a broken mark is as no mark", "block", cases.run())
    cases.expect("the marks go under the platform root", "block", cases.run(session="s3", state_env=False))
    cases.expect("one mark file there", ["s3.json"],
                 sorted(p.name for p in (cases.work / "platform" / "state" / "ready-units").glob("*")))
    shutil.rmtree(cases.marks, ignore_errors=True)
    cases.marks.write_text("a file where the folder should be")
    cases.expect("marks that cannot be written keep it silent", "pass", cases.run(session="s4"))
    cases.marks.unlink()


def record_is_not_read_without_a_unit(cases: Cases) -> None:
    """With nothing to name, the hook ends before it opens the conversation record."""
    sys.path.insert(0, str(SOURCE / "hooks"))
    import ready_units_gate  # noqa: PLC0415

    def refuse(*_args, **_options):
        raise AssertionError("the record was read")

    ready_units_gate.current_turn = refuse
    os.environ.update({"AGENT_ROOT": str(cases.agent), "AGENT_TIER": "normal", "AGENT_CHILD": "0",
                       "READY_UNITS_STATE_DIR": str(cases.marks)})
    payload = {"session_id": "s9", "transcript_path": str(cases.work / "t1.jsonl")}
    for case, want, rows in [("no ready unit: the record is not read", "not read", [row("L1", status="▶")]),
                             ("a ready unit: the record is read", "read", [row("L1")])]:
        cases.clear()
        cases.plan(*rows)
        try:
            ready_units_gate.reason_to_block(payload)
            got = "not read"
        except AssertionError:
            got = "read"
        cases.expect(case, want, got)


def main() -> int:
    with tempfile.TemporaryDirectory() as folder:
        cases = Cases(Path(folder))
        readiness(cases)
        work_files(cases)
        tiers(cases)
        silences(cases)
        held(cases)
        repeats(cases)
        record_is_not_read_without_a_unit(cases)
    if cases.fails:
        print(f"test-ready-units-gate: {cases.fails} of {cases.count} failed")
        return 1
    cases.millis.sort()
    print(f"test-ready-units-gate: all passed ({cases.count} cases, hook per call: median "
          f"{statistics.median(cases.millis):.0f} ms, max {cases.millis[-1]:.0f} ms)")
    return 0


if __name__ == "__main__":
    sys.exit(main())
