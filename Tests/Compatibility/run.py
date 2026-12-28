#!/usr/bin/env python3
"""Offline compatibility tests. Run with python3 Tests/Compatibility/run.py from Skymra."""
from contextlib import contextmanager
import json
import os
import plistlib
import select
from pathlib import Path
import subprocess
import tempfile

from recovery import recovery

HERE = Path(__file__).resolve().parent
SOURCES = HERE.parents[1] / "Sources"
OS_BUILD = "26C62"
# Mirror a continuing fade, revalidate, move above the limit, then return to it.
LIMITED_STEPS = [str(k) for k in range(2099, 2089, -1)] + ["sync 1900", "2700.125", "2700.375", "set 88 2500"]


def build(root):
    # Compile unchanged production logic without linking the live display adapter.
    sources = [SOURCES / name for name in ("Brightness.swift", "Engine.swift", "Recovery.swift",
                                           "Solar.swift", "UpdateHealth.swift")]
    combined = "\n".join(path.read_text() for path in sources)
    for forbidden in ("usleep", "dlopen", "dlsym", "NSClassFromString", "objc_getClass", "CoreBrightness.framework",
                      "applicationSupportDirectory", "userDomainMask", "UserDefaults", "NSHomeDirectory"):
        if forbidden in combined:
            raise RuntimeError(f"Refusing to compile: found {forbidden}")
    executable = root / "compatibility"
    subprocess.run(["xcrun", "swiftc", "-swift-version", "5", "-parse-as-library", "-O",
                    *map(str, sources), str(HERE / "Fixture.swift"), "-o", str(executable)], cwd=root, check=True)
    return executable


def cases():
    yield "warm-ramp", "3400", "success", ""
    yield "warm-ramp-next", "2100", "success", ""
    yield "warm-ramp-stuck", "3400", "restore", "still appears warm"
    yield "control", "2100", "success", ""
    yield "control-value-only", "1900", "success", ""
    yield "control-value-only", "wake 2700", "success", ""
    yield "manual-value-only", "2100", "baseline", "Turn off"
    for fault in ("missing-period", "missing-commit", "invalid-period", "invalid-commit", "unknown-value-only"):
        yield fault, "2100", "startup", "Cannot read Night Shift"
    yield "control-evening", "3400", "success", ""
    yield "wake-command", "wake 3075", "success", ""
    yield "stuck-factor", "3400", "ignored", "did not confirm"
    yield "wake-stuck-factor", "wake 3400", "ignored", "did not confirm"
    yield "ignore-evening", "wake 3400", "ignored", "did not prepare"
    yield "ignore-evening", "3400", "ignored", "did not apply"
    for fault in ("old", "new", "framework"):
        yield fault, "2100", "startup", "requires a compatible"
    for client, selectors in {
        "CBBlueLightClient": ["setEnabled:"],
        "CBTrueToneClient": ["setEnabled:", "setMode:withPeriod:"],
        "BrightnessSystemClient": ["copyPropertyForKey:", "setProperty:forKey:"],
    }.items():
        yield "missing-" + client, "2100", "startup", "Missing " + client
        for selector in selectors:
            for fault in ("missing-", "changed-"):
                yield fault + client + "." + selector, "2100", "startup", "Unsupported CoreBrightness interface"
    for name in ("CBBlueReductionStatus", "BlueLightReductionCCTRange", "ColorAdaptationModeMapping",
                 "ColorAdaptationMode", "ColorAdaptationEnabled", "LabShift", "BlueLightReductionCCTTargetKey",
                 "BlueLightReductionFactor", "ColorRamp"):
        yield "absent-" + name, "2100", "startup", "Cannot read"
    for fault in ("bad-range", "bad-mapping", "bad-white", "bad-lab", "bad-target", "bad-factor",
                  "reversed", "invalid-flag"):
        yield fault, "2100", "startup", ""
    yield "scheduled", "2100", "baseline", "Turn off"
    yield "unavailable", "2100", "baseline", "unavailable"
    for fault in ("missing-", "changed-"):
        yield fault + "CBBlueLightClient.setEnabled:withOption:", "3400", "baseline", "Unsupported CoreBrightness interface"
    for fault in ("timed-override", "unknown-override", "unsupported-override", "timestamped-override"):
        yield fault, "3400", "ignored", "did not confirm"
    for name in ("CBBlueReductionStatus", "BlueLightReductionCCTRange", "ColorAdaptationModeMapping",
                 "ColorAdaptationMode", "ColorAdaptationEnabled", "LabShift", "BlueLightReductionCCTTargetKey"):
        yield "reject-" + name, "2100", "rejected", ""
        # Start with True Tone on. Request native warmth to require it to stay
        # off, or deep warmth to exercise the additional mapping and LabShift.
        kelvin = "3400" if name in ("ColorAdaptationEnabled", "BlueLightReductionCCTTargetKey") else "2100"
        yield "ignore-" + name, kelvin, "ignored", ""
    yield "excess-white", "2100", "fallback", "2700"
    yield "lost-white", "2100", "feedback-error", "white point"
    for key in ("LabShift", "ColorAdaptationMode", "ColorAdaptationModeMapping"):
        yield "exit-" + key, "2100\n3400", "leaving", "did not apply"
    yield "queued", "3400\n3100\noff\nsync 3150\nwake 3150\nretry\n3200", "queued", "did not apply"
    yield "cannot-restore", "2100\noff 42", "restore", "Restoration incomplete"


def feedback(args, root, env, command):
    # Keep stdin open for the engine's first real poll timeout. An immediate
    # EOF would trigger restoration before white-point feedback ever runs.
    lines = []
    with subprocess.Popen(args, cwd=root, env=env, stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                          stderr=subprocess.PIPE, bufsize=0) as worker:
        def receive():
            if not select.select([worker.stdout], [], [], 8)[0]:
                raise subprocess.TimeoutExpired(args, 8)
            lines.append(worker.stdout.readline())

        try:
            worker.stdin.write((command+"\n").encode())
            for _ in range(3):  # READY, OK, then asynchronous WARN or ERROR
                receive()
            if lines[-1].startswith(b"WARN "):
                for step in LIMITED_STEPS:
                    worker.stdin.write((step+"\n").encode())
                    receive()
                worker.stdin.write(b"off\n")
                receive()
                if (root / "state" / "Display.json").exists():
                    lines.append(b"off did not clear the journal before EOF\n")
            tail, errors = worker.communicate(timeout=5)
        except subprocess.TimeoutExpired:
            worker.kill()
            tail, errors = worker.communicate()
            errors += b"Timed out waiting for feedback"
    return subprocess.CompletedProcess(args, worker.returncode, (b"".join(lines)+tail).decode(), errors.decode())


def run(exe, fault, command, phase, message):
    root = exe.parent
    journal = root / "state" / "Display.json"
    if journal.exists():
        raise RuntimeError("Unexpected leftover test journal")
    marker = journal.with_name("VerifiedOSBuild")
    marker.unlink(missing_ok=True)
    if phase == "feedback-error":
        # Exercise the normal deep-warmth feedback timer after verification.
        marker.write_text(OS_BUILD)
    args = [str(exe), fault]
    env = {"HOME": str(root), "CFFIXED_USER_HOME": str(root), "TEST_OS_BUILD": OS_BUILD}
    if phase in ("fallback", "feedback-error"):
        child = feedback(args, root, env, command)
    else:
        child = subprocess.run(args, cwd=root, env=env, text=True, capture_output=True, input=command+"\n", timeout=10)
    lines = child.stdout.splitlines()
    if not lines or not lines[-1].startswith("TEST "):
        return "FAIL", (child.stdout + child.stderr)[:1500]
    _, writes, injected, retained, restored = lines.pop().split()
    if child.returncode != int(phase in ("startup", "restore", "feedback-error")):
        return "FAIL", child.stdout
    if phase != "feedback-error":
        expected = OS_BUILD if phase in ("success", "queued") else None
        recorded = marker.read_text() if marker.exists() else None
        if recorded != expected:
            return "FAIL", f"VerifiedOSBuild {recorded!r}, expected {expected!r}\n{child.stdout}"
    if phase == "restore":
        result = lines[:2] == ["READY", "OK"] and injected == retained == "true" and restored == "false" and journal.exists()
        if result:
            journal.rename(root / (fault + "-retained.json"))
    else:
        result = retained == "false" and restored == "true" and not journal.exists()
        result &= (int(writes) == 0) == (phase in ("startup", "baseline"))
        result &= (injected == "true") == (phase in ("ignored", "rejected", "fallback", "feedback-error", "leaving", "queued"))
        if result and phase == "ignored" and lines == ["READY", "OK"]:
            return "GAP", f"worker reported OK at {command} K after a silent no-op"
    if phase == "fallback":
        # A forced 2100 K correction precedes the protective switch. Clamped
        # commands still return a warning, with no repeated 2700 K writes.
        targets = [2100, 2100, 2700, 2700.125, 2700.375, 2700]
        result &= (lines[:2] == ["READY", "OK"] and lines[-2] == "OK"
                   and len(lines[2:-2]) == 1 + len(LIMITED_STEPS)
                   and all(line.startswith("WARN ") and message in line for line in lines[2:-3])
                   and lines[-3].startswith("APPLIED 88 ") and message in lines[-3]
                   and lines[-1].startswith("FALLBACK true ") and json.loads(lines[-1].split(" ", 2)[2]) == targets)
    elif phase == "success":
        result &= lines == ["READY", "OK"]
    elif phase == "queued":
        result &= (len(lines) == 4 and lines[0] == "READY" and lines[1].startswith("ERROR ")
                   and message in lines[1] and lines[2:] == ["OK", "OK"])
    else:
        prefix = {"startup": [], "restore": ["READY", "OK"], "feedback-error": ["READY", "OK"],
                  "leaving": ["READY", "OK"]}.get(phase, ["READY"])
        result &= lines[:-1] == prefix and lines[-1].startswith("ERROR ") and message in lines[-1]
    return ("PASS", "") if result else ("FAIL", child.stdout)


def identified_commands(exe):
    root = exe.parent
    directory = root / "state"
    marker = directory / "VerifiedOSBuild"
    env = {"HOME": str(root), "CFFIXED_USER_HOME": str(root), "TEST_OS_BUILD": OS_BUILD}
    for fault, commands, replies in [
        ("warm-ramp", "set 21 wake 2100\nset 22 3400\noff 23", ["APPLIED 21", "APPLIED 22", "RESTORED 23"]),
        ("warm-ramp", "set 31 3400\noff 32", ["APPLIED 31", "RESTORED 32"]),
        ("control", "set 41 3400\nset 42 sync 2100\noff 43", ["APPLIED 41", "APPLIED 42", "RESTORED 43"]),
        ("control", "set 51 wake 3400\nset 52 2100\noff 53", ["APPLIED 51", "APPLIED 52", "RESTORED 53"]),
        ("ignore-evening", "set 7 3400\nset 8 3000\noff 9", ["ERROR", "RESTORED 9"]),
        ("control", "set 10 off", ["ERROR"]),
        ("control", "set bad 3000", ["ERROR"]),
    ]:
        child = subprocess.run([exe, fault], cwd=root, env=env, text=True, capture_output=True,
                               input=commands + "\n", timeout=10)
        lines = child.stdout.splitlines()
        observed = ["ERROR" if line.startswith("ERROR ") else line for line in lines[1:-1]]
        okay = (child.returncode == 0 and lines[:1] == ["READY"] and observed == replies
                and lines[-1].endswith(f" {str(fault == 'ignore-evening').lower()} false true")
                and not (directory / "Display.json").exists())
        yield "identified-" + commands.splitlines()[0], okay, child.stdout + child.stderr
        marker.unlink(missing_ok=True)


def diagnostics(exe):
    root = exe.parent
    directory = root / "state"
    journal = directory / "Display.json"
    snapshot = dict(range=[2700, 4100, 6500], mode=1, mapping={"1": 0, "2": 0.4, "3": 0.8},
                    lab={"a": -4.5, "b": 2.1}, toneEnabled=True, temperature=2700,
                    period=-1, commit=False, fade=0)
    env = {"HOME": str(root), "CFFIXED_USER_HOME": str(root), "TEST_OS_BUILD": OS_BUILD}
    for fault, saved, code, word in [
        ("control", None, 0, "ready"), ("active", snapshot, 0, "override"),
        ("live-tone", None, 2, "Warm white point"),
        ("live-tone", dict(snapshot, toneEnabled=False, skymraSession={"whiteX": 0.313}), 1, "still appears warm"),
        ("control-value-only", None, 0, "ready"),
        ("manual-value-only", None, 2, "already active"),
        ("timed-active", dict(snapshot, skymraSession={}), 2, "conflict"),
        ("missing-CBBlueLightClient.setEnabled:withOption:", None, 1, "Unsupported"),
        ("foreign", None, 2, "already active"), ("mirrored", None, 2, "built-in"),
        ("control", snapshot, 2, "Recovery"), ("unavailable", None, 2, "unavailable"),
        ("scheduled", None, 2, "schedule"), ("new", None, 1, "compatible"),
        ("absent-ColorRamp", snapshot, 1, "white point"),
        ("active", dict(snapshot, mode=-1), 1, "Invalid display recovery")]:
        if saved is not None:
            directory.mkdir(exist_ok=True)
            journal.write_text(json.dumps(saved))
        def contents():
            return {f.name: f.read_bytes() for f in directory.glob("*")}
        before = contents()
        child = subprocess.run([exe, fault, "--check"], cwd=root, env=env, text=True,
                               capture_output=True, timeout=10)
        okay = (child.returncode == code and child.stdout.startswith("CHECK 0 ") and
                word in child.stdout and before == contents())
        yield "diagnostic-" + fault, okay, child.stdout + child.stderr
        journal.unlink(missing_ok=True)

    # A pending recovery is the first potential write after an OS update.
    # Check that invalid settings and unreadable APIs keep the journal intact.
    for fault, data in [
        ("control", "{"), ("control", json.dumps(dict(snapshot, range=[6500,4100,2700]))),
        ("control", json.dumps(dict(snapshot, mapping={"1": 0}))),
        ("control", json.dumps(dict(snapshot, temperature=-100))),
        ("control", json.dumps(dict(snapshot, targetForm="valueOnly", period=0))),
        ("control", json.dumps(dict(snapshot, targetForm="valueOnly", commit=True))),
        ("control", json.dumps(dict(snapshot, targetForm="unknown"))),
        ("absent-LabShift", json.dumps(snapshot))]:
        journal.write_text(data)
        child = subprocess.run([exe, fault], cwd=root, env=env, text=True, capture_output=True,
                               input="2100\n", timeout=10)
        okay = (child.returncode == 1 and child.stdout.startswith("ERROR ") and
                "TEST 0 false true true" in child.stdout and journal.read_text() == data)
        yield "pending-" + fault, okay, child.stdout + child.stderr
        journal.unlink(missing_ok=True)

    # A previous process's valid recovery journal alone cannot certify this OS.
    journal.write_text(json.dumps(snapshot))
    child = subprocess.run([exe, "control"], cwd=root, env=env, text=True, capture_output=True,
                           input="off\n", timeout=10)
    okay = (child.returncode == 0 and child.stdout.startswith("READY\nOK\n") and
            not journal.exists() and not (directory / "VerifiedOSBuild").exists())
    yield "update-recovery-only", okay, child.stdout + child.stderr

    # A missing acquisition selector must never disable the original recovery path.
    journal.write_text(json.dumps(snapshot))
    child = subprocess.run([exe, "missing-CBBlueLightClient.setEnabled:withOption:"], cwd=root,
                           env=env, text=True, capture_output=True, input="off\n", timeout=10)
    okay = (child.returncode == 0 and child.stdout.startswith("READY\nOK\n") and not journal.exists()
            and child.stdout.endswith(" false false true\n"))
    yield "session-recovery", okay, child.stdout + child.stderr

    # Check repeated Lab shifts, drift and forced correction at a fixed white point.
    child = subprocess.run([exe, "bounded-lab"], cwd=root, env=env, text=True, capture_output=True, timeout=10)
    yield "bounded-lab", child.returncode == 0 and child.stdout.strip() == "LAB OK", child.stdout + child.stderr


@contextmanager
def isolated_worker(exe):
    """Give each new session a private display journal, even if a test aborts."""
    with tempfile.TemporaryDirectory(dir=exe.parent) as tmp:
        root = Path(tmp)
        binary = root / exe.name
        os.link(exe, binary)
        env = {"HOME": tmp, "CFFIXED_USER_HOME": tmp, "TEST_OS_BUILD": OS_BUILD}
        def run(*args, commands=""):
            return subprocess.run([binary, *args], cwd=root, env=env, input=commands, text=True,
                                  capture_output=True, timeout=10)

        yield run, root / "state"


def session_recovery(exe):
    """Replay a captured fixture session after losing the acquisition selector."""
    with isolated_worker(exe) as (run, directory):
        journal = directory / "Display.json"
        trace = run("trace", commands="3400\noff 42\n")
        snapshots = (plistlib.loads(path.read_bytes()) for path in directory.glob("step-*.plist"))
        saved = next((state for state in snapshots if state["CBBlueReductionStatus"]["BlueReductionEnabled"]
                      and state["BlueLightReductionCCTTargetKey"]["BlueLightReductionCCTTargetValue"] == 3400), None)
        if trace.returncode or "RESTORED 42" not in trace.stdout or not saved:
            yield "session-recovery-trace", False, trace.stdout + trace.stderr
            return
        raw = saved.pop("journal")
        (directory / "replay.plist").write_bytes(plistlib.dumps(saved))
        for fault in ("missing-", "changed-"):
            journal.write_bytes(raw)
            child = run("replay", fault + "CBBlueLightClient.setEnabled:withOption:", "--recover-if-owned")
            okay = (child.returncode == 0 and "Restored and verified" in child.stdout
                    and child.stdout.endswith(" false false true\n") and not journal.exists())
            yield "active-recovery-" + fault + "selector", okay, child.stdout + child.stderr

    for fault, expected in [
        ("session-steps", "SESSION OK"), ("wake-morning", "MORNING OK"),
        ("wake-evening", "WAKE OK"), ("wake-deep", "WAKE OK"), ("wake-bounded", "WAKE OK"),
        ("wake-delayed", "WAKE OK"), ("wake-slow", "WAKE OK"),
        ("delayed-factor", "FACTOR OK"), ("wake-delayed-factor", "FACTOR OK"),
        ("external-timed", "CONFLICT OK"), ("external-unknown", "CONFLICT OK"),
        ("external-missing", "CONFLICT OK"),
    ]:
        with isolated_worker(exe) as (run, directory):
            child = run(fault)
            conflict = expected == "CONFLICT OK"
            okay = (child.returncode == 0 and child.stdout.strip() == expected
                    and (directory / "Display.json").is_file() == conflict
                    and (directory / "Display.conflict").is_file() == conflict)
            yield fault, okay, child.stdout + child.stderr


def updates(exe):
    # Restart on the same simulated system, then change only the OS build.
    root = exe.parent
    directory = root / "state"
    marker = directory / "VerifiedOSBuild"
    marker.unlink(missing_ok=True)
    updated = "26C63"
    for name, build_id, fault, commands, expected, error in [
        ("idle", OS_BUILD, "control", "off", None, False),
        ("unknown", None, "control", "3400\noff", None, False),
        ("first", OS_BUILD, "control", "3400\noff", OS_BUILD, False),
        ("same", OS_BUILD, "update-apply", "3400\noff", OS_BUILD, False),
        ("ordinary-guard", OS_BUILD, "ignore-evening", "3400", OS_BUILD, True),
        ("changed", updated, "update-apply", "3400", OS_BUILD, True),
        ("strength", updated, "update-factor", "3400", OS_BUILD, True),
        ("restore-read", updated, "update-restore", "3400\noff", OS_BUILD, True),
        ("retry", updated, "update-apply", "3400\nretry\n3300\noff", updated, True),
        ("verified", updated, "update-restore", "3400\noff", updated, False),
    ]:
        env = {"HOME": str(root), "CFFIXED_USER_HOME": str(root)}
        if build_id:
            env["TEST_OS_BUILD"] = build_id
        child = subprocess.run([exe, fault], cwd=root, env=env, text=True, capture_output=True,
                               input=commands + "\n", timeout=10)
        recorded = marker.read_text() if marker.exists() else None
        lines = child.stdout.splitlines()
        errors = [line for line in lines if line.startswith("ERROR ")]
        okay = (child.returncode == 0 and lines[:1] == ["READY"] and recorded == expected
                and len(errors) == int(error) and not (directory / "Display.json").exists()
                and lines[-1].endswith(f" {str(error).lower()} false true"))
        if error and fault.startswith("update-"):
            okay &= any("macOS update check" in line for line in errors)
        if name == "idle":
            okay &= "TEST 0 " in child.stdout
        yield "update-" + name, okay, f"Marker {recorded!r}, expected {expected!r}\n{child.stdout}{child.stderr}"
    marker.unlink(missing_ok=True)


def main():
    counts = dict(PASS=0, GAP=0, FAIL=0)
    with tempfile.TemporaryDirectory(prefix="skymra-compat-", dir="/private/tmp") as tmp:
        exe = build(Path(tmp))
        for checks in (diagnostics, updates, session_recovery, recovery, identified_commands):
            for name, okay, details in checks(exe):
                counts["PASS" if okay else "FAIL"] += 1
                if not okay:
                    print("FAIL", name, details[:400])
        for case in cases():
            outcome, details = run(exe, *case)
            counts[outcome] += 1
            if details:
                print(outcome, case[0], details)
    print("Compatibility:", counts)
    return int(bool(counts["FAIL"] or counts["GAP"]))


if __name__ == "__main__":
    raise SystemExit(main())
