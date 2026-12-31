"""A unique temporary bundle exercises the real stdio and menu transport."""
import json
import pathlib
import plistlib
import subprocess
import tempfile
import uuid

with tempfile.TemporaryDirectory() as tmp:
    root = pathlib.Path(tmp) / "Fixture.app/Contents"
    binary = root / "MacOS/Fixture"
    binary.parent.mkdir(parents=True)
    (root / "Info.plist").write_bytes(plistlib.dumps(dict(CFBundleExecutable="Fixture", CFBundlePackageType="APPL",
        LSUIElement=True, CFBundleIdentifier="local.skymra.fixture." + uuid.uuid4().hex)))
    subprocess.run(["xcrun","swiftc","-swift-version","5","-parse-as-library","Sources/MCP.swift",
                    "Sources/MenuBridge.swift","Tests/MCP/Stub.swift","-o",binary],check=True)
    subprocess.run(["codesign","--force","--options","runtime","-s","-",binary.parents[2]],check=True)
    menu = subprocess.Popen([binary],stdout=subprocess.PIPE,text=True)
    try:
        assert menu.stdout.readline().strip() == "ready"
        def send(method, params=None, ident=None):
            data = dict(jsonrpc="2.0",method=method,params=params or {})
            if ident is not None:
                data["id"]=ident
            return json.dumps(data)+"\n"
        def tool(name, args, ident):
            return send("tools/call",dict(name="skymra_"+name,arguments=args),ident)
        lines = (send("initialize",dict(protocolVersion="2025-06-18"),0)
                 + send("notifications/initialized") + send("tools/list",{},1)
                 + tool("settings",dict(enabled=True),None)
                 + tool("status",{},2) + tool("settings",dict(enabled=True),3) + tool("status",{},4))
        response = subprocess.run([binary,"--mcp"],input=lines,capture_output=True,text=True,timeout=12,check=True)
        replies = [json.loads(line) for line in response.stdout.splitlines()]
        assert [r["id"] for r in replies] == list(range(5))
        assert len(replies[1]["result"]["tools"]) == 3
        for reply, expected in zip(replies[2:], [False, True, True]):
            assert not reply["result"]["isError"], reply
            assert json.loads(reply["result"]["content"][0]["text"]) == dict(enabled=expected)
        invalid = [{}, {"enabled": 1}, {"login":"false"}, {"night":1899}, {"night":3100},
                   {"night":1950}, {"evening":5100}, {"evening":2900}, {"brightness":0.5},
                   {"latitude":1}, {"enabled":False,"night":False}]
        hello = send("initialize",dict(protocolVersion="2025-11-25"),"hello")+send("notifications/initialized")
        requests = (tool("settings", {"enabled":False}, "early")+hello
                    + "".join(tool("settings",patch,i) for i,patch in enumerate(invalid))
                    + "{" + "x"*65537 + "\n" + send("ping", {}, "end"))
        process = subprocess.run([binary,"--mcp"],input=requests,capture_output=True,text=True,timeout=8,check=True)
        results = [json.loads(line) for line in process.stdout.splitlines()]
        assert len(results)==len(invalid)+4 and results[0]["error"]["code"] == -32002
        assert all(row["error"]["code"] == -32602 for row in results[2:-2])
        assert results[-2]["error"]["code"] == -32700 and results[-1]["result"] == {}
        print("PASS  MCP initialization, tool discovery, notification isolation and menu round trip.")
    finally:
        menu.terminate()
        menu.wait(timeout=5)
    offline = subprocess.run([binary,"--mcp"],input=hello+tool("settings",{"enabled":True},1),
                             capture_output=True,text=True,timeout=8,check=True)
    assert json.loads(offline.stdout.splitlines()[-1])["result"]["isError"]
