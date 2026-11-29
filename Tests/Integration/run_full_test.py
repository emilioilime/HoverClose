#!/usr/bin/env python3
"""Opt-in desktop integration test. Only closes disposable fixture windows.

Run manually after installing/starting HoverClose. No launch item is installed.
"""
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import time
import traceback

ROOT = Path(__file__).resolve().parents[2]
STAGE = Path((ROOT / "build/fixture-path.txt").read_text().strip())
APP = STAGE / "HoverClose Test Fixture.app"
DRIVER = STAGE / "driver"
INSPECT = Path("/Applications/HoverClose.app/Contents/MacOS/HoverClose")
WORK = Path(tempfile.mkdtemp(prefix="HoverClose-live-test.", dir="/private/tmp"))
REPORT = WORK / "fixture.json"
COMMANDS = WORK / "commands.json"
OUTPUT = ROOT / ("build/integration-overview-result.json" if "--overview-only" in sys.argv else "build/integration-result.json")
FRONT = "HoverClose Test Front"
TARGET = "HoverClose Test Target A"
PREFIX = "local.emilio.HoverCloseTestFixture.space."
CMD = 1 << 20
results = {"work": str(WORK), "checks": [], "started": time.time(), "passed": False}
pid = None
sequence = 0


def run(*args, timeout=8):
    result = subprocess.run([str(x) for x in args], capture_output=True, text=True, timeout=timeout)
    if result.returncode:
        raise RuntimeError(f"Command failed: {args!r}: {result.stderr or result.stdout}")
    return result.stdout


def state():
    try:
        return json.loads(REPORT.read_text())
    except (FileNotFoundError, json.JSONDecodeError):
        return {}


def wait_for(predicate, description, seconds=15):
    end = time.monotonic() + seconds
    while time.monotonic() < end:
        value = predicate()
        if value:
            return value
        time.sleep(0.1)
    raise AssertionError(f"Timed out: {description}; fixture={state()}")


def check(name, condition, evidence=None):
    results["checks"].append({"name": name, "passed": bool(condition), "evidence": evidence})
    print(("PASS" if condition else "FAIL") + ": " + name, flush=True)
    if not condition:
        raise AssertionError(name)


def inspect():
    return json.loads(run(INSPECT, "--inspect"))


def command(name, title=None):
    global sequence
    sequence += 1
    obj = {"sequence": sequence, "command": name}
    if title is not None:
        obj["title"] = title
    temp = COMMANDS.with_suffix(".tmp")
    temp.write_text(json.dumps(obj))
    temp.replace(COMMANDS)
    if name != "quit":
        wait_for(lambda: any(e.get("sequence") == sequence for e in state().get("events", [])),
                 f"fixture command {name}")


def titles():
    return [w["title"] for w in state().get("windows", [])]


def key(code, flags=0, action="press", mode="desktop"):
    run(DRIVER, pid, "key", mode, code, flags, action)
    time.sleep(0.05)


def move(entry):
    run(DRIVER, pid, "move", "overview", entry["x"], entry["y"])


def safe_fixture_thumb(windows, nonfront=False, resolvable=False):
    return next((w for w in windows if w.get("identifier", "").startswith(PREFIX)
                 and w.get("hitSelf") and (not resolvable or w.get("resolvable"))
                 and (not nonfront or w.get("testTitle") != FRONT)), None)


def exit_overview_if_needed():
    overview = inspect()
    if overview["windows"]:
        entry = safe_fixture_thumb(overview["windows"])
        if not entry:
            raise RuntimeError("Overview is open but no visible fixture thumbnail is available for guarded Escape")
        move(entry)
        key(53, mode="overview")
        wait_for(lambda: not inspect()["windows"], "overview exit")


def foreground():
    exit_overview_if_needed()
    command("activate", FRONT)
    run("open", "-a", APP)
    wait_for(lambda: state().get("frontmost"), "fixture foreground")
    time.sleep(0.25)


try:
    app_state = json.loads((Path.home() / "Library/Logs/HoverClose/status.json").read_text())
    check("Resident engine is authorized and enabled", app_state.get("trusted") and app_state.get("enabled"), app_state)
    os.kill(app_state["pid"], 0)
    run("open", "-n", "-a", APP, "--args", REPORT, COMMANDS)
    first = wait_for(lambda: state().get("time"), "fixture initial report")
    wait_for(lambda: state().get("time", 0) > first, "fixture report heartbeat")
    pid = state()["pid"]
    os.kill(pid, 0)
    check("Fixture is alive and produces advancing reports", True, {"pid": pid})
    overview = inspect()
    check("Installed app has Accessibility permission", overview.get("trusted"))
    foreground()
    if "--overview-only" not in sys.argv:
        command("clear")
        key(0)  # a
        key(13)  # w
        key(13, action="down")
        key(13, action="repeat")
        key(13, action="up")
        key(13, action="down")  # deliberately omit this key-up
        key(13)  # fresh physical press must recover from missing release
        expected = "a" + "w" * 5
        def test_text():
            return "".join(e.get("characters", "") for e in state().get("events", [])
                           if e.get("kind") == "keyDown" and e.get("sourceTag") == 1212372047)
        observed = wait_for(lambda: test_text() if len(test_text()) >= len(expected) else None,
                            "all tagged test keystrokes")
        check("Normal desktop typing remains intact", observed == expected, {"taggedText": observed})
        before = titles()
        key(13, CMD)
        wait_for(lambda: FRONT not in titles(), "ordinary desktop CmdW")
        check("Normal desktop CmdW closes Front only", sorted(titles()) == sorted(t for t in before if t != FRONT), titles())
    
    if FRONT not in titles():
        command("create", FRONT)
    if TARGET not in titles():
        command("create", TARGET)
    foreground()
    check("Front is restored before overview test", FRONT in titles(), titles())
    if not inspect()["windows"]:
        run("open", "-a", "/System/Applications/Mission Control.app")
    entry = wait_for(lambda: safe_fixture_thumb(inspect()["windows"], nonfront=True, resolvable=True),
                     "visible uniquely resolvable test target in overview")
    chosen = entry["testTitle"]
    check("Selected target is a disposable non-front window", chosen.startswith("HoverClose Test") and chosen != FRONT, entry)
    move(entry)
    time.sleep(0.25)
    before = titles()
    key(13, CMD, action="down", mode="overview")
    wait_for(lambda: chosen not in titles(), "hovered target close")
    after = titles()
    check("Overview CmdW closes hovered target only", sorted(after) == sorted(t for t in before if t != chosen), after)
    check("Previously active Front survives overview CmdW", FRONT in after)
    remaining = wait_for(lambda: safe_fixture_thumb(inspect()["windows"]), "remaining test thumbnail")
    move(remaining)
    key(13, CMD, action="repeat", mode="overview")
    key(13, CMD, action="repeat", mode="overview")
    key(13, CMD, action="up", mode="overview")
    check("Holding CmdW does not close another window", after == titles(), titles())
    # No additional request: allow any delayed old operation to reveal itself.
    time.sleep(1)
    check("No second delayed close", after == titles(), titles())
    results["passed"] = True
except Exception as error:
    results["error"] = str(error)
    results["overviewAtFailure"] = inspect()
    results["traceback"] = traceback.format_exc()
    print("FAILED: " + str(error), flush=True)
finally:
    results["finalFixture"] = state()
    if pid:
        try:
            exit_overview_if_needed()
        except Exception as error:
            results["cleanupOverviewError"] = str(error)
        try:
            command("quit")
        except Exception as error:
            results["cleanupFixtureError"] = str(error)
    results["finished"] = time.time()
    OUTPUT.write_text(json.dumps(results, indent=2, ensure_ascii=False))
    print(f"RESULT: {OUTPUT}", flush=True)
sys.exit(0 if results["passed"] else 1)
