"""Reopen the state after each write of a normal session in a fresh offline worker."""
from copy import deepcopy
import json
import os
from pathlib import Path
import plistlib
import select
import struct
import subprocess
import tempfile


def recovery(exe):
    for suffix in ("", "-zero", "-value-only", "-daylight"):
        for name, okay, details in replay_session(exe, suffix):
            yield name + suffix, okay, details
    for target in (3375.25, 1900):
        yield from replay_session(exe, "", wake=target)
    yield from sleep_recovery(exe)
    yield from active_conflicts(exe)
    yield from interrupted_commands(exe)


def sleep_recovery(exe):
    """Keep the same child and journal across lid close and wake."""
    for condition in ("dark", "warm", "slow", "stuck", "amber", "edited", "race"):
        with tempfile.TemporaryDirectory(dir=exe.parent) as tmp:
            root = Path(tmp)
            binary = root / exe.name
            os.link(exe, binary)
            env = {"HOME": tmp, "CFFIXED_USER_HOME": tmp, "TEST_OS_BUILD": "26C62"}
            journal = root / "state" / "Display.json"
            with subprocess.Popen([binary, "sleep-" + condition + "-daylight"], cwd=root, env=env,
                                  stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.PIPE,
                                  bufsize=0) as child:
                replies = []
                saved = None
                try:
                    child.stdin.write(b"set 1 2100\nsleep 2\n")
                    for _ in range(3):
                        if not select.select([child.stdout], [], [], 5)[0]:
                            raise subprocess.TimeoutExpired(child.args, 5)
                        replies.append(child.stdout.readline())
                    saved = journal.read_bytes() if journal.exists() else None
                    journal.with_name("awake").touch()
                    output, errors = child.communicate(b"off 3\n", timeout=5)
                except subprocess.TimeoutExpired:
                    child.kill()
                    output, errors = child.communicate()
                    errors += b"Timed out waiting for sleep recovery"
            okay = replies == [b"READY\n", b"APPLIED 1\n", b"DEFERRED 2\n"] and saved
            conflict = condition in ("edited", "race")
            if conflict or condition in ("stuck", "amber"):
                reason = b"conflict" if conflict else b"still appears warm" if condition == "amber" else b"white point"
                okay = (okay and child.returncode == 1 and reason in output and b"RESTORED" not in output
                        and output.endswith(b"LIVE 0 true true\n") and journal.read_bytes() == saved
                        and journal.with_name("Display.conflict").exists() == conflict)
            else:
                okay = (okay and child.returncode == 0 and output == b"RESTORED 3\nLIVE 0 false true\n"
                        and not journal.exists())
            yield "sleep-" + condition, bool(okay), (b"".join(replies) + output + errors).decode()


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
    state["CBBlueReductionStatus"]["BlueLightReductionAlgoOverride"] = 0
    state["BlueLightReductionFactor"]["BlueLightReductionFactorValue"] = 0.0
    replay.write_bytes(plistlib.dumps(state))
    proc = run("replay", "--recover-if-owned")
    yield name + "-inactive-automatic", rejected(proc), proc.stdout + proc.stderr
    proc = run("replay", "--restore")
    okay = (proc.returncode == 0 and proc.stdout.endswith(" false false true\n")
            and not journal.exists() and not marker.exists())
    yield name + "-inactive-explicit", okay, proc.stdout + proc.stderr


def replay_session(exe, suffix, wake=None):
    root = exe.parent
    directory = root / "state"
    journal = directory / "Display.json"
    replay = directory / "replay.plist"
    env = {"HOME": str(root), "CFFIXED_USER_HOME": str(root), "TEST_OS_BUILD": "26C62"}

    def worker(*args, commands=""):
        return subprocess.run([exe, *args], cwd=root, env=env, input=commands, capture_output=True,
                              text=True, timeout=10)

    commands = f"wake {wake}\n" if wake else "3400\n2100\n2050\n3400\n1900\n1901\n"
    if suffix == "-daylight":
        commands = "2100\n2050\n3400\n1900\n1901\n"
    trace = worker("trace" + suffix, commands=commands + "off 42\n")
    steps = sorted(directory.glob("step-*.plist"), key=lambda f: int(f.stem.split("-")[1]))
    okay = (trace.returncode == 0 and not journal.exists() and len(steps) > (7 if wake else 25)
            and trace.stdout.splitlines()[:-1] == ["READY"] + ["OK"] * len(commands.splitlines()) + ["RESTORED 42"])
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
        if expected in ("ready", "blocked"):
            okay &= (proc.returncode == (0 if expected == "ready" else 2) and retained
                     and proc.stdout.startswith("CHECK 0 "))
        elif expected == "reject":
            okay &= (proc.returncode == 1 and retained and "REPLAY 0 true true " in proc.stdout)
        elif expected == "failed":
            okay &= proc.returncode == 1 and retained and " true false false" in proc.stdout
        elif expected == "ignored":
            okay &= proc.returncode == 1 and retained and proc.stdout.endswith("REPLAY 2 true true false\n")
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
    if suffix == "-daylight":
        # After clamshell sleep the idle strength's duration changed from -1 to 0.
        # The saved and live 6500 K targets and all other settings still matched.
        saved = dict(json.loads(baseline["journal"]), fade=-1)
        drift = dict(baseline, journal=json.dumps(saved).encode())
        yield "sleep-idle-check", *run(drift, "--check", "blocked", "already match")
        yield "sleep-idle-launch", *run(drift, None, "idle", "READY")
        yield "sleep-idle-recover", *run(drift, automatic, "idle", "already restored")
        warm = dict(drift, ColorRamp={"ColorRampWhitePointTarget": [0.461, 0.413]})
        yield "sleep-still-warm", *run(warm, automatic, "reject", "still appears warm")
        for key, value in [("fade", 4), ("skymraSession", {}), ("temperature", 6400)]:
            changed = dict(drift, journal=json.dumps(dict(saved, **{key: value})).encode())
            message = "conflict" if key == "temperature" else "archive"
            yield "sleep-changed-" + key, *run(changed, automatic, "reject", message)
        for key, value in [("BlueLightReductionAlgoOverride", 2), ("BlueLightReductionAlgoOverrideTimestamp", 1),
                           ("BlueReductionMode", 1), ("BlueReductionEnabled", True)]:
            edited = deepcopy(drift)
            edited[night][key] = value
            message = "conflict" if key.startswith("BlueReduction") else "archive"
            yield "sleep-external-" + key, *run(edited, automatic, "reject", message)
        journal.with_name("Display.conflict").touch()
        yield "sleep-disputed", *run(drift, automatic, "reject", "archive")
    if suffix == "-value-only":
        value = "BlueLightReductionCCTTargetValue"
        short = struct.unpack("f", struct.pack("f", 0.1))[0]
        idle = {value: 6500, "BlueLightReductionCCTTargetPeriod": short, "BlueLightReductionCCTTargetCommit": False}
        saved = json.loads(baseline["journal"])
        yield "neutral-target", baseline[target] == idle and saved["temperature"] == 2700, repr(baseline[target])
        warm = dict(baseline, ColorRamp={"ColorRampWhitePointTarget": [0.461, 0.413]})
        for command in (automatic, explicit):
            yield "stale-ramp" + command, *run(warm, command, "reject", "still appears warm")
        yield "original-shape", *run(dict(baseline, **{target: {value: 2700}}), automatic, "idle", "already restored")
        for key, changed in [(value, 2701), ("BlueLightReductionCCTTargetPeriod", 0.0),
                             ("BlueLightReductionCCTTargetCommit", True)]:
            altered = deepcopy(baseline)
            altered[target][key] = changed
            yield "different-" + key, *run(altered, automatic, "reject", "archive")
        unfinished = deepcopy(baseline)
        # Match the exact single-precision duration reported by CoreBrightness.
        correction = struct.unpack("f", struct.pack("f", 0.65))[0]
        unfinished[target].update(BlueLightReductionCCTTargetValue=1900.0, BlueLightReductionCCTTargetPeriod=correction)
        yield "unconfirmed", *run(unfinished, automatic, "reject", "confirmation")
        yield "ignored-restore", *run(unfinished, explicit, "ignored", "Restoration incomplete", "replay-failed")
        yield "explicit-restore", *run(unfinished, explicit, "restore", "Restored and verified")
        manual = deepcopy(snapshots[0])
        manual[night]["BlueReductionEnabled"] = True
        manual["BlueLightReductionFactor"]["BlueLightReductionFactorValue"] = 1.0
        for command in (automatic, explicit):
            yield "manual-override" + command, *run(manual, command, "reject", "conflict")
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
        lost_shift = deep_exit and not zero_mode and (not wake or state[mapping] == baseline[mapping])
        ambiguous = state != baseline and (state[span] == baseline[span] or lost_shift)
        if ambiguous:
            yield f"pending-step-{number}", *run(state, automatic, "reject", "confirmation")
        command = explicit if ambiguous else automatic
        outcome = "idle" if state == baseline else "restore"
        text = "already restored" if state == baseline else "Restored and verified"
        yield f"recover-{wake or 'fade'}-step-{number}", *run(state, command, outcome, text)

    for path in steps:
        path.unlink()
    if wake:
        yield from wake_recovery(wake, snapshots, run)
        yield from repeated_wake(wake, run, worker, directory)
        yield from interrupted_tone_changes(wake, run, worker, directory)
        replay.unlink()
        return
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
    manual = deepcopy(baseline)
    manual[target]["BlueLightReductionCCTTargetValue"] += 1
    manual[target]["BlueLightReductionCCTTargetPeriod"] = 0.0
    yield "manual-zero-inactive", *run(manual, automatic, "reject", "archive")
    yield "manual-zero-preserved", *run(manual, explicit, "archive", "Kept current")
    yield "manual-inactive", *run(changed, automatic, "reject", "archive")
    yield "manual-preserved", *run(changed, explicit, "archive", "Kept current")
    yield "recovery-readback", *run(warm, explicit, "failed", "incomplete", fault="replay-failed")
    replay.unlink()


def wake_recovery(kelvin, snapshots, run):
    """Reuse the actual persisted wake intent, then vary one field at a time."""
    night = "CBBlueReductionStatus"
    target = "BlueLightReductionCCTTargetKey"
    value = "BlueLightReductionCCTTargetValue"
    mapping = "ColorAdaptationModeMapping"
    active = next(s for s in reversed(snapshots) if s[night]["BlueReductionEnabled"])
    prefix = f"wake-{kelvin}-"
    journal = json.loads(active["journal"])
    recorded = (active[target][value] == kelvin and active[target]["BlueLightReductionCCTTargetPeriod"] == 0
                and journal.get("skymraSession", {}).get("wakeTarget") == kelvin)
    yield prefix + "recorded", recorded, "Missing or mismatched wake target"
    yield prefix + "diagnostic", *run(active, "--check", "ready", "override")
    # An active wake can request exactly the saved idle target.
    # It still needs a matching journal, range and live session.
    same = dict(journal, temperature=kelvin, period=0, commit=False)
    yield prefix + "same-target-check", *run(dict(active, journal=json.dumps(same).encode()), "--check", "ready", "override")
    yield prefix + "restart", *run(active, None, "restore", "READY")
    yield prefix + "explicit", *run(active, "--restore", "restore", "Restored and verified")
    edited = {}
    for name, field, key, change in [
        ("other-target", target, value, kelvin + 1),
        # Exactly representable as a Float, inside the ordinary fade tolerance.
        ("near-target", target, value, kelvin + 1/128),
        ("zero-factor", "BlueLightReductionFactor", "BlueLightReductionFactorValue", 0.0),
        ("committed", target, "BlueLightReductionCCTTargetCommit", True),
        ("timed", night, "BlueLightReductionAlgoOverride", 4),
        ("timestamp", night, "BlueLightReductionAlgoOverrideTimestamp", 1),
        ("schedule", night, "BlueReductionMode", 1),
        ("custom-factor", "BlueLightReductionFactor", "BlueLightReductionFactorValue", 0.5),
        ("inactive-mapping", mapping, "2", 0.125),
        ("other-lab", "LabShift", "a", 9.125),
    ]:
        edited[name] = deepcopy(active)
        edited[name][field][key] = change
    edited["missing-override"] = deepcopy(active)
    del edited["missing-override"][night]["BlueLightReductionAlgoOverride"]
    edited["other-range"] = dict(active, BlueLightReductionCCTRange=[2500.0, 4000.0, 6500.0])
    edited["manual-tone"] = dict(active, ColorAdaptationEnabled=not active["ColorAdaptationEnabled"])
    # A previous build's bare baseline and an ordinary fade journal must
    # never give permission to reset even a plausible uncommitted target.
    legacy = dict(journal)
    del legacy["skymraSession"]
    edited["old-journal"] = dict(active, journal=json.dumps(legacy).encode())
    edited["no-wake"] = dict(active, journal=json.dumps(dict(legacy, skymraSession={})).encode())
    if kelvin >= 2600:
        switched = deepcopy(active)
        switched[mapping]["2"] = 0.0
        switched["ColorAdaptationMode"] = 2
        edited["other-mode"] = switched
    for name, state in edited.items():
        reason = "schedule" if name == "schedule" else "conflict"
        yield prefix + name + "-check", *run(state, "--check", "blocked", reason)
        for command in ("--recover-if-owned", "--restore"):
            yield prefix + name + command, *run(state, command, "reject", "conflict")
    for session in (None, {"wakeTarget": 6500}, {"wakeTarget": "3400"}, {"previousWakeTarget": 3000}):
        broken = dict(active, journal=json.dumps(dict(legacy, skymraSession=session)).encode())
        yield prefix + "malformed", *run(broken, "--restore", "reject", "Invalid display recovery")


def repeated_wake(kelvin, run, worker, directory):
    """Reuse an active session across two wake events, then a normal fade."""
    prefix = f"repeat-{kelvin}-"
    next_k = kelvin + 75
    trace = worker("trace", commands=f"3400\nwake {kelvin}\nwake {next_k}\n{next_k+1}\n{next_k+2}\noff 77\n")
    okay = trace.returncode == 0 and trace.stdout.splitlines()[:-1] == ["READY"] + ["OK"] * 5 + ["RESTORED 77"]
    yield prefix + "trace", okay, trace.stdout + trace.stderr
    if not okay:
        return
    paths = sorted(directory.glob("step-*.plist"), key=lambda f: int(f.stem.split("-")[1]))
    states = [plistlib.loads(path.read_bytes()) for path in paths]
    for path in paths:
        path.unlink()
    target = "BlueLightReductionCCTTargetKey"
    value = "BlueLightReductionCCTTargetValue"
    period = "BlueLightReductionCCTTargetPeriod"
    first, second, resumed, retired = [next(s for s in states if s[target][value] == temp)
                                       for temp in (kelvin, next_k, next_k+1, next_k+2)]
    intent = json.loads(second["journal"])["skymraSession"]
    yield prefix + "replace", (intent["wakeTarget"] == next_k and intent["previousWakeTarget"] == kelvin
                                and second[target][period] == 0), str(intent)
    for name, sample in (("first", first), ("second", second)):
        yield prefix + name, *run(sample, "--recover-if-owned", "restore", "Restored and verified")
    # Just before the new CCT setter the previous target is still live.
    before = dict(second, **{target: first[target]})
    yield prefix + "before-cct", *run(before, "--recover-if-owned", "restore", "Restored and verified")
    yield prefix + "replaced", *run(dict(before, journal=resumed["journal"]), "--restore", "reject", "conflict")
    yield prefix + "fade", (abs(resumed[target][period] - 4.8) < 0.0001 and abs(retired[target][period] - 4.8) < 0.0001
                             and json.loads(retired["journal"])["skymraSession"] == {}), trace.stdout
    stale = dict(second, journal=retired["journal"])
    for command in ("--recover-if-owned", "--restore"):
        yield prefix + "retired" + command, *run(stale, command, "reject", "conflict")


def interrupted_tone_changes(kelvin, run, worker, directory):
    """Stop after each journal or tone write when replacing a wake target."""
    prefix = f"tone-{kelvin}-"
    changes = ["wake 3400", "wake 2030", "1901"] if kelvin < 2600 else ["wake 2100", "2100"]
    for change in changes:
        trace = worker("trace", commands=f"wake {kelvin}\n{change}\noff 71\n")
        paths = sorted(directory.glob("step-*.plist"), key=lambda f: int(f.stem.split("-")[1]))
        samples = [plistlib.loads(path.read_bytes()) for path in paths]
        for path in paths:
            path.unlink()
        interrupted = [state for state in samples
                       if "pendingTone" in json.loads(state["journal"])["skymraSession"]
                       and state["BlueLightReductionCCTTargetKey"]["BlueLightReductionCCTTargetPeriod"] == 0]
        okay = trace.returncode == 0 and len(interrupted) >= 2 and "RESTORED 71" in trace.stdout
        yield prefix + change + "-trace", okay, trace.stdout + trace.stderr
        # A journal is committed before the next setter. Pair it with the
        # preceding display snapshot to replay a crash between those writes.
        for num, (before, after) in enumerate(zip(samples, samples[1:])):
            if before["journal"] == after["journal"]:
                continue
            boundary = dict(before, journal=after["journal"])
            name = prefix + change + f"-journal-{num}"
            yield name, *run(boundary, "--recover-if-owned", "restore", "Restored and verified")
            pending = json.loads(after["journal"])["skymraSession"].get("pendingTone", {})
            if kelvin >= 2600 and "adjust" in pending:
                yield name + "-explicit", *run(boundary, "--restore", "restore", "Restored and verified")
                for field, key, value in [("ColorAdaptationModeMapping", "3", 0.125), ("LabShift", "a", 9.125)]:
                    foreign = deepcopy(boundary)
                    foreign[field][key] = value
                    yield name + field, *run(foreign, "--restore", "reject", "conflict")
                for field, value in [("ColorAdaptationMode", 3), ("ColorAdaptationEnabled", False)]:
                    foreign = dict(boundary, **{field: value})
                    yield name + field, *run(foreign, "--restore", "reject", "conflict")
        for num, state in enumerate(interrupted):
            yield prefix + change + str(num), *run(state, "--recover-if-owned", "restore", "Restored and verified")
            foreign = deepcopy(state)
            foreign["ColorAdaptationModeMapping"]["1"] = 0.125
            yield prefix + change + str(num) + "-foreign", *run(foreign, "--restore", "reject", "conflict")
