"""Reopen the state after each write of a normal session in a fresh offline worker."""
from copy import deepcopy
import json
import os
from pathlib import Path
import plistlib
import select
import subprocess
import tempfile


def recovery(exe):
    for suffix in ("", "-zero"):
        for name, okay, details in replay_session(exe, suffix):
            yield name + suffix, okay, details
    yield from active_conflicts(exe)
    yield from interrupted_commands(exe)


def interrupted_commands(exe):
    """Simulate edits during settling and a silently ignored forced correction."""
    cases = (("race-acquire", "3400\n"), ("race-rejected", "3400\n"),
             ("race-acquire-target", "3400\n"), ("race-restore-target", "3400\noff 42\n"),
             ("race-restore", "2100\noff 42\n"), ("race-mapping-before", "2100\noff 42\n"),
             ("race-mapping-after", "2100\noff 42\n"), ("ignore-period", ""))
    for name, commands in cases:
        with tempfile.TemporaryDirectory(dir=exe.parent) as tmp:
            root = Path(tmp)
            binary = root / exe.name
            os.link(exe, binary)
            env = {"HOME": tmp, "CFFIXED_USER_HOME": tmp, "TEST_OS_BUILD": "26C62"}
            child = subprocess.run([binary, name], cwd=root, env=env, input=commands, text=True,
                                   capture_output=True, timeout=10)
            journal = root / "state" / "Display.json"
            if name == "ignore-period":
                okay = child.returncode == 0 and child.stdout == "PERIOD OK\n" and not journal.exists()
            else:
                before = journal.with_name("before-edit")
                lines = child.stdout.splitlines()
                expected = ["READY", "OK"] if "off" in commands else ["READY"]
                okay = (child.returncode == 1 and lines[:-2] == expected
                        and lines[-2].startswith("ERROR ") and "conflict" in lines[-2].lower()
                        and lines[-1] == "LIVE 0 true true"
                        and before.is_file() and journal.is_file() and before.read_bytes() == journal.read_bytes())
            yield name, okay, child.stdout + child.stderr


def active_conflicts(exe):
    """Use the pipe acknowledgement as a barrier before simulating an external edit."""
    for field, temperature in (("target", 3400), ("schedule", 3400), ("tone", 3400),
                               ("lab", 2100), ("mapping", 2100)):
        for path, command in (("off", b"off 42\n"), ("sync", b"sync 3250\n"),
                              ("eof", b""), ("error", b"invalid\n"), ("apply", b"3300\n")):
            # Give each worker a separate journal, even if a failed test leaves files behind.
            with tempfile.TemporaryDirectory(dir=exe.parent) as tmp:
                root = Path(tmp)
                binary = root / exe.name
                os.link(exe, binary)
                env = {"HOME": tmp, "CFFIXED_USER_HOME": tmp, "TEST_OS_BUILD": "26C62"}
                journal = root / "state" / "Display.json"
                marker = journal.with_name("Display.conflict")
                with subprocess.Popen([binary, "live-" + field], cwd=root, env=env, stdin=subprocess.PIPE,
                                      stdout=subprocess.PIPE, stderr=subprocess.PIPE, bufsize=0) as child:
                    child.stdin.write(f"{temperature}\n".encode())
                    replies = []
                    try:
                        for _ in range(2):
                            if not select.select([child.stdout], [], [], 5)[0]:
                                raise subprocess.TimeoutExpired(child.args, 5)
                            replies.append(child.stdout.readline())
                        saved = journal.read_bytes() if journal.exists() else None
                        journal.with_name("edit").touch()
                        output, errors = child.communicate(command, timeout=5)
                    except subprocess.TimeoutExpired:
                        child.kill()
                        output, errors = child.communicate()
                        errors += b"Timed out waiting for conflict"
                        saved = None
                lines = output.splitlines()
                okay = (replies == [b"READY\n", b"OK\n"] and child.returncode == 1
                        and len(lines) == 2 and lines[0].startswith(b"ERROR ") and b"conflict" in lines[0].lower()
                        and lines[1] == b"LIVE 0 true true" and b"RESTORED" not in output
                        and saved and journal.exists() and journal.read_bytes() == saved
                        and marker.is_file() and marker.read_bytes() == b"")
                name = f"live-{field}-{path}"
                yield name, bool(okay), (b"".join(replies) + output + errors).decode()
                if okay and field in ("target", "mapping") and path in ("off", "eof"):
                    yield from restart_conflict(binary, env, saved, name, verify_baseline=path == "eof")


def restart_conflict(binary, env, saved, name, verify_baseline):
    """Reuse the actual edit, journal and marker left by the worker that refused to write."""
    directory = binary.parent / "state"
    journal = directory / "Display.json"
    marker = directory / "Display.conflict"
    replay = directory / "replay.plist"

    def run(*args):
        return subprocess.run([binary, *args], cwd=binary.parent, env=env, input="", text=True,
                              capture_output=True, timeout=10)

    def rejected(proc):
        return (proc.returncode == 1 and proc.stdout.startswith("ERROR ")
                and proc.stdout.endswith("REPLAY 0 true true false\n")
                and journal.is_file() and journal.read_bytes() == saved
                and marker.is_file() and marker.read_bytes() == b"")

    if verify_baseline:
        # macOS independently restored the exact baseline before relaunch.
        proc = run("control")
        okay = (proc.returncode == 0 and proc.stdout == "READY\nTEST 0 false false true\n"
                and not journal.exists() and not marker.exists())
        yield name + "-verified", okay, proc.stdout + proc.stderr
        return

    for suffix, args in [("launch", []), ("automatic", ["--recover-if-owned"]), ("explicit", ["--restore"])]:
        proc = run("replay", *args)
        yield name + "-" + suffix, rejected(proc), proc.stdout + proc.stderr

    # Disabling Night Shift removes the active conflict. Require a deliberate
    # --restore before repairing the remaining target or mapping.
    state = plistlib.loads(replay.read_bytes())
    state["CBBlueReductionStatus"]["BlueReductionEnabled"] = False
    state["BlueLightReductionFactor"]["BlueLightReductionFactorValue"] = 0.0
    replay.write_bytes(plistlib.dumps(state))
    proc = run("replay", "--recover-if-owned")
    yield name + "-inactive-automatic", rejected(proc), proc.stdout + proc.stderr
    proc = run("replay", "--restore")
    okay = (proc.returncode == 0 and proc.stdout.endswith(" false false true\n")
            and not journal.exists() and not marker.exists())
    yield name + "-inactive-explicit", okay, proc.stdout + proc.stderr


def replay_session(exe, suffix):
    root = exe.parent
    directory = root / "state"
    journal = directory / "Display.json"
    replay = directory / "replay.plist"
    env = {"HOME": str(root), "CFFIXED_USER_HOME": str(root), "TEST_OS_BUILD": "26C62"}

    def worker(*args, commands=""):
        return subprocess.run([exe, *args], cwd=root, env=env, input=commands, capture_output=True,
                              text=True, timeout=10)

    trace = worker("trace" + suffix, commands="3400\n2100\n2050\n3400\n1900\n1901\noff 42\n")
    steps = sorted(directory.glob("step-*.plist"), key=lambda f: int(f.stem.split("-")[1]))
    okay = (trace.returncode == 0 and not journal.exists() and len(steps) > 25
            and trace.stdout.splitlines()[:-1] == ["READY"] + ["OK"] * 6 + ["RESTORED 42"])
    yield "tagged-restore-and-trace", okay, trace.stdout + trace.stderr
    if not okay:
        return

    snapshots = [plistlib.loads(path.read_bytes()) for path in steps]
    baseline = snapshots[-1]
    night = "CBBlueReductionStatus"
    target = "BlueLightReductionCCTTargetKey"
    span = "BlueLightReductionCCTRange"
    mapping = "ColorAdaptationModeMapping"

    def run(state, command, expected, message, fault="replay"):
        fields = state.copy()
        raw = fields.pop("journal")
        replay.write_bytes(plistlib.dumps(fields))
        if raw:
            journal.write_bytes(raw)
        proc = worker(fault + suffix, *([command] if command else []))
        backups = list(directory.glob("Display-*.superseded"))
        retained = journal.exists() and journal.read_bytes() == raw
        okay = message in proc.stdout
        if expected == "reject":
            okay &= (proc.returncode == 1 and retained and "REPLAY 0 true true " in proc.stdout)
        elif expected == "failed":
            okay &= proc.returncode == 1 and retained and " true false false" in proc.stdout
        elif expected == "archive":
            okay &= (proc.returncode == 0 and not journal.exists() and "REPLAY 0 false true " in proc.stdout
                     and len(backups) == 1 and backups[0].read_bytes() == raw)
        else:
            okay &= (proc.returncode == 0 and not journal.exists()
                     and proc.stdout.endswith(" false true true\n" if expected == "idle" else " false false true\n"))
            if expected == "idle":
                okay &= "REPLAY 0 " in proc.stdout
            if expected == "range":
                okay &= "REPLAY 1 " in proc.stdout
        if expected != "archive":
            okay &= not backups
        for backup in backups:
            backup.unlink()
        journal.unlink(missing_ok=True)
        journal.with_name("Display.conflict").unlink(missing_ok=True)
        return okay, proc.stdout + proc.stderr

    automatic = "--recover-if-owned"
    explicit = "--restore"
    yield "nothing-pending", *run(dict(baseline, journal=b""), explicit, "idle", "No pending")
    yield "startup-already-restored", *run(baseline, None, "idle", "READY")
    yield "startup-interrupted", *run(snapshots[0], None, "range", "READY")
    for number, state in enumerate(snapshots, 1):
        # The range is restored before the target and fade. A deep session
        # can also lose its Lab signature just before the mapping is restored.
        deep_exit = (state[target]["BlueLightReductionCCTTargetValue"] < 2600
                     and state["LabShift"] == baseline["LabShift"]
                     and (state["ColorAdaptationMode"] != baseline["ColorAdaptationMode"]
                          or state[mapping] != baseline[mapping]))
        zero_mode = state[mapping] == baseline[mapping] and state[mapping]["2"] == 0 and state["ColorAdaptationMode"] == 2
        ambiguous = state != baseline and (state[span] == baseline[span] or (deep_exit and not zero_mode))
        if ambiguous:
            yield f"pending-step-{number}", *run(state, automatic, "reject", "confirmation")
        command = explicit if ambiguous else automatic
        outcome = "idle" if state == baseline else "restore"
        text = "already restored" if state == baseline else "Restored and verified"
        yield f"recover-step-{number}", *run(state, command, outcome, text)

    for path in steps:
        path.unlink()
    if suffix:
        replay.unlink()
        return

    warm = next(s for s in snapshots if s[target]["BlueLightReductionCCTTargetValue"] == 3400)
    deep = next(s for s in snapshots if s[target]["BlueLightReductionCCTTargetValue"] == 2050)
    conflicts = {}
    for name, state, field, key, value in [
        ("manual-night", baseline, night, "BlueReductionEnabled", True),
        ("manual-night-range", snapshots[0], night, "BlueReductionEnabled", True),
        ("schedule", warm, night, "BlueReductionMode", 1),
        ("unavailable", deep, night, "BlueReductionAvailable", False),
        ("committed-target", warm, target, "BlueLightReductionCCTTargetCommit", True),
        ("custom-period", warm, target, "BlueLightReductionCCTTargetPeriod", 7),
        ("unrelated-mapping", deep, mapping, "1", 0.125),
        ("unrelated-lab", deep, "LabShift", "a", 9.125),
        ("custom-factor", warm, "BlueLightReductionFactor", "BlueLightReductionFactorValue", 0.5),
    ]:
        conflicts[name] = deepcopy(state)
        conflicts[name][field][key] = value
    conflicts["custom-range"] = dict(warm, **{span: [2500.0, 4100.0, 6500.0]})
    conflicts["manual-tone"] = dict(warm, ColorAdaptationEnabled=True)
    # An already-zero entry in the original mapping does not prove that
    # a manual True Tone toggle was the start of deep warmth.
    for mode in (2, 3):
        changed = deepcopy(conflicts["manual-tone"])
        changed[mapping]["2"] = 0.0
        changed["ColorAdaptationMode"] = mode
        original = json.loads(changed["journal"])
        original.update(mapping=changed[mapping], mode=mode, toneEnabled=False)
        changed["journal"] = json.dumps(original).encode()
        conflicts[f"manual-tone-mode-{mode}"] = changed
    for name, state in conflicts.items():
        for command in (automatic, explicit):
            yield name + command, *run(state, command, "reject", "conflict")
    yield "startup-conflict", *run(conflicts["manual-night"], None, "reject", "conflict")
    changed = dict(baseline, ColorAdaptationEnabled=False)
    yield "manual-inactive", *run(changed, automatic, "reject", "archive")
    yield "manual-preserved", *run(changed, explicit, "archive", "Kept current")
    yield "recovery-readback", *run(warm, explicit, "failed", "incomplete", fault="replay-failed")
    replay.unlink()
