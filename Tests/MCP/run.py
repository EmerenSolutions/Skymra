"""Exercise real stdio and local IPC in two disposable app bundles."""
from contextlib import contextmanager
import json
from pathlib import Path
import plistlib
import select
import shutil
import subprocess
import tempfile
import uuid


def bundle(folder, executable=None):
    root = folder / "Fixture.app/Contents"
    binary = root / "MacOS/Fixture"
    binary.parent.mkdir(parents=True)
    info = dict(CFBundleExecutable="Fixture", CFBundlePackageType="APPL",
                LSUIElement=True, CFBundleIdentifier="local.skymra.fixture." + uuid.uuid4().hex)
    (root / "Info.plist").write_bytes(plistlib.dumps(info))
    if executable:
        shutil.copy2(executable, binary)
    else:
        subprocess.run(["xcrun", "swiftc", "-swift-version", "5", "-parse-as-library",
                        "Sources/MCP.swift", "Sources/MenuBridge.swift", "Sources/StatusProbe.swift",
                        "Sources/ClientIdentity.swift", "Sources/MCPAccess.swift",
                        "Tests/MCP/AccessTests.swift", "Tests/MCP/Stub.swift", "-o", binary], check=True)
    subprocess.run(["codesign", "--force", "--options", "runtime", "-s", "-", root.parent], check=True)
    return binary


def read(process):
    assert select.select([process.stdout], [], [], 7)[0], "Timed out waiting for fixture"
    line = process.stdout.readline()
    assert line, "Unexpected EOF"
    return line.strip()


@contextmanager
def menu(binary, *flags):
    with subprocess.Popen([binary, *flags], stdout=subprocess.PIPE, text=True) as app:
        try:
            assert read(app) == "ready"
            yield app
        finally:
            if app.poll() is None:
                app.terminate()
            app.wait(timeout=5)


def message(method, params=None, ident=None):
    data = dict(jsonrpc="2.0", method=method, params=params or {})
    if ident is not None:
        data["id"] = ident
    return json.dumps(data)


def initialize(version):
    return message("initialize", dict(protocolVersion=version, capabilities={},
                   clientInfo=dict(name="offline", version="1")), 0)


def tool(name, args, ident):
    return message("tools/call", dict(name="skymra_" + name, arguments=args), ident)


@contextmanager
def client(binary, *flags):
    # Each reply must arrive before the next input, with stdin still open.
    with subprocess.Popen([binary, "--mcp", *flags], stdin=subprocess.PIPE,
                          stdout=subprocess.PIPE, text=True) as child:
        def send(line):
            print(line, file=child.stdin, flush=True)

        def ask(line):
            send(line)
            reply = json.loads(read(child))
            assert reply["id"] == json.loads(line)["id"], reply
            return reply

        def call(name, args=None, *, unavailable=False):
            result = ask(tool(name, args or {}, 1))["result"]
            assert result["isError"] == unavailable, result
            value = result["content"][0]["text"]
            return value if unavailable else json.loads(value)

        try:
            assert ask(tool("settings", {"enabled": True}, "early"))["error"]["code"] == -32002
            version = "2025-06-18"
            assert ask(initialize(version))["result"]["protocolVersion"] == version
            send(message("notifications/initialized"))
            tools = ask(message("tools/list", {}, 2))["result"]["tools"]
            assert {t["name"] for t in tools} == {"skymra_status", "skymra_diagnostics", "skymra_settings", "skymra_action"}
            send(tool("settings", dict(enabled=True), None))
            yield call
            child.stdin.close()
            assert child.wait(timeout=5) == 0
            assert not child.stdout.read()
        finally:
            if child.poll() is None:
                child.kill()


def check_protocol(binary):
    invalid = [{}, {"enabled": 1}, {"login": "false"}, {"night": 1899}, {"night": 3100},
               {"night": 1950}, {"evening": 5100}, {"evening": 2900}, {"brightness": 0.5},
               {"latitude": 1}, {"enabled": False, "night": False}]
    # Versions requiring JSON-RPC batches must negotiate a supported revision.
    lines = [initialize("2025-03-26"), message("notifications/initialized")]
    lines += [tool("settings", patch, i + 1) for i, patch in enumerate(invalid)]
    ping = message("ping", {}, "boundary")
    lines += [tool("action", args, 400 + i) for i, args in enumerate(
        [{}, {"action": "approve"}, {"action": "quit", "login": False}])]
    lines += [ping.ljust(65536), ping.ljust(65537), "{", message("ping", {}, "end")]
    process = subprocess.run([binary, "--mcp"], input="\n".join(lines) + "\n",
                             capture_output=True, text=True, timeout=8, check=True)
    results = [json.loads(line) for line in process.stdout.splitlines()]
    assert len(results) == len(invalid) + 8
    assert results[0]["result"]["protocolVersion"] == "2025-11-25"
    assert all(row["error"]["code"] == -32602 for row in results[1:-4])
    assert results[-4]["result"] == {} and results[-4]["id"] == "boundary"
    assert all(row["error"]["code"] == -32700 for row in results[-3:-1])
    assert results[-1]["id"] == "end" and results[-1]["result"] == {}


with tempfile.TemporaryDirectory() as tmp:
    # Use the physical path for AppKit's sandbox extension when /var is a symlink.
    work = Path(tmp).resolve()
    first = bundle(work / "first")
    second = bundle(work / "second", first)
    check_protocol(first)
    with menu(first, "--deny"), client(first) as denied:
        for name, args in [("status", {}), ("diagnostics", {}), ("settings", {"enabled": True}), ("action", {"action": "quit"})]:
            assert "denied" in denied(name, args, unavailable=True)
    with menu(first, "--pending"), client(first) as pending:
        assert "approval" in pending("settings", {"enabled": True}, unavailable=True)
    with client(first) as call, menu(second), client(second) as other:
        call("settings", {"enabled": True}, unavailable=True)
        with menu(first):
            assert "approval" in call("status", unavailable=True)
            assert call("status") == dict(enabled=False, brightnessPercent=42, nightShift=False, trueTone=True)
            assert call("settings", {"enabled": True}) == {"requested": {"enabled": True}}
            assert call("diagnostics") == dict(display="idle", recoveryFilePresent=False,
                                               displayCheck="pending", conflict=True)
            assert not other("status")["enabled"]
            assert call("status")["enabled"]
            with client(first, "--blocked") as slow:
                for _ in range(2):
                    assert slow("status") == dict(enabled=True, brightnessPercent=None, nightShift=None, trueTone=None)
                assert slow("settings", {"enabled": False}) == {"requested": {"enabled": False}}
                assert not call("status")["enabled"]
            call("settings", {"enabled": True})
        call("status", unavailable=True)
        with menu(first) as restarted:
            assert "approval" in call("status", unavailable=True)
            assert not call("status")["enabled"]
            assert call("action", {"action": "quit"}) == {"requested": "quit"}
            assert restarted.wait(timeout=5) == 0
    print("PASS  MCP consent, interactive stdio, validation, grant persistence, revocation, menu isolation, sensor timeout, Off, restart and quit.")
