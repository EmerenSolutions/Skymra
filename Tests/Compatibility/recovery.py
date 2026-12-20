"""Reopen the state after each write of a normal session in a fresh offline worker."""
from copy import deepcopy
import plistlib
import subprocess


def recovery(exe):
    for suffix in ("", "-zero"):
        for name, okay, details in replay_session(exe, suffix):
            yield name + suffix, okay, details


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
    for name, state in conflicts.items():
        for command in (automatic, explicit):
            yield name + command, *run(state, command, "reject", "conflict")
    yield "startup-conflict", *run(conflicts["manual-night"], None, "reject", "conflict")
    changed = dict(baseline, ColorAdaptationEnabled=False)
    yield "manual-inactive", *run(changed, automatic, "reject", "archive")
    yield "manual-preserved", *run(changed, explicit, "archive", "Kept current")
    yield "recovery-readback", *run(warm, explicit, "failed", "incomplete", fault="replay-failed")
    replay.unlink()
