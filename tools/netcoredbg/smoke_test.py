#!/usr/bin/env python3
"""Protocol smoke test for the patched netcoredbg (#837).

Launches a small .NET app with Hot Reload, applies one real delta made by the
repository's delta helper, and disconnects.

Usage: tools/netcoredbg/smoke_test.py <path to netcoredbg>

Needs the .NET 10 SDK. The Roslyn assemblies the helper compiles against are
downloaded from the asset pinned in tools/bundled-tools.lock.json, unless
MINK_ROSLYN_DIR already names them.
"""

import base64
import hashlib
import json
import os
from pathlib import Path
import platform
import queue
import shutil
import struct
import subprocess
import sys
import tempfile
import threading
import time
import urllib.request
import zipfile

ROOT = Path(__file__).resolve().parents[2]
TIMEOUT = 30

PROGRAM = """using System;
using System.Threading;

static class Program
{
    static void Main()
    {
        System.Diagnostics.Debug.WriteLine("mink-debugger-log");
        while (true)
        {
            Console.WriteLine(Message() + " " + Environment.ProcessId);
            Thread.Sleep(100);
        }
    }

    static string Message()
    {
        return "before-apply";
    }
}
"""

PROJECT = """<Project Sdk="Microsoft.NET.Sdk">
  <PropertyGroup><OutputType>Exe</OutputType><TargetFramework>net10.0</TargetFramework></PropertyGroup>
</Project>
"""


def roslyn_dir(work):
    configured = os.environ.get("MINK_ROSLYN_DIR")
    if configured:
        return Path(configured)
    lock = json.loads((ROOT / "tools/bundled-tools.lock.json").read_text())
    tool = next(t for t in lock["tools"] if t["name"] == "roslyn-language-server")
    machine = "arm64" if platform.machine().lower() in ("arm64", "aarch64") else "x64"
    asset = tool["assets"][f"macos-{machine}"]
    archive = work / "roslyn.nupkg"
    urllib.request.urlretrieve(asset["url"], archive)
    digest = hashlib.sha256(archive.read_bytes()).hexdigest()
    assert digest == asset["sha256"], f"Roslyn SHA-256 mismatch: {digest}"
    with zipfile.ZipFile(archive) as bundle:
        bundle.extractall(work / "roslyn")
    return next((work / "roslyn").rglob("Microsoft.CodeAnalysis.CSharp.dll")).parent


def build(project, *arguments):
    subprocess.run(["dotnet", "build", str(project), "--nologo", "-v", "q", *arguments], check=True)


def reference_assemblies():
    dotnet = Path(os.environ.get("DOTNET_ROOT") or Path(shutil.which("dotnet")).resolve().parent)
    packs = [p for p in (dotnet / "packs/Microsoft.NETCore.App.Ref").iterdir() if p.name.startswith("10.")]
    newest = max(packs, key=lambda p: [int(part) for part in p.name.split("-")[0].split(".")])
    return [str(p) for p in (newest / "ref/net10.0").glob("*.dll")]


class Adapter:
    def __init__(self, debugger):
        self.process = subprocess.Popen(
            [debugger, "--interpreter=vscode"], stdin=subprocess.PIPE, stdout=subprocess.PIPE
        )
        self.messages = queue.Queue()
        self.output = ""
        self.log_category = None
        self.sequence = 0
        threading.Thread(target=self.read, daemon=True).start()

    def read(self):
        stream = self.process.stdout
        while line := stream.readline():
            if line.startswith(b"Content-Length:"):
                stream.readline()
                self.messages.put(json.loads(stream.read(int(line.split(b":")[1]))))

    def pump(self, deadline):
        message = self.messages.get(timeout=max(0.0, deadline - time.monotonic()))
        if message.get("event") == "output":
            text = message["body"].get("output", "")
            if "mink-debugger-log" in text:
                self.log_category = message["body"].get("category")
            else:
                self.output += text
        return message

    def request(self, command, arguments=None):
        self.sequence += 1
        body = json.dumps(
            {"seq": self.sequence, "type": "request", "command": command, "arguments": arguments or {}}
        ).encode()
        self.process.stdin.write(b"Content-Length: %d\r\n\r\n" % len(body) + body)
        self.process.stdin.flush()
        deadline = time.monotonic() + TIMEOUT
        while True:
            message = self.pump(deadline)
            if message["type"] == "response" and message["request_seq"] == self.sequence:
                assert message["success"], f"{command} failed: {message.get('message')}"
                return message.get("body", {})

    def wait_output(self, text):
        deadline = time.monotonic() + TIMEOUT
        while text not in self.output:
            self.pump(deadline)


def make_delta(helper, roslyn, assembly, source):
    request = {
        "baseline_assembly_path": str(assembly),
        "baseline_sources": [{"file_path": str(source), "text": PROGRAM}],
        "updated_sources": [
            {"file_path": str(source), "text": PROGRAM.replace("before-apply", "after-apply")}
        ],
        "references": reference_assemblies(),
        "assembly_name": "App",
        "history": [],
        "generation": 1,
    }
    result = subprocess.run(
        ["dotnet", str(helper), "-"],
        input=json.dumps(request).encode(),
        capture_output=True,
        check=True,
        timeout=120,
        env=dict(os.environ, MINK_ROSLYN_DIR=str(roslyn)),
    )
    response = json.loads(result.stdout)
    assert response.get("applied_deltas"), response
    return response["applied_deltas"][0]


def main():
    debugger = str(Path(sys.argv[1]).resolve())
    with tempfile.TemporaryDirectory(prefix="mink-netcoredbg-smoke-") as temp:
        work = Path(temp).resolve()
        roslyn = roslyn_dir(work)
        build(
            ROOT / "tools/hot-reload/MinkHotReloadDelta/MinkHotReloadDelta.csproj",
            "-c", "Release", f"-p:RoslynDir={roslyn}{os.sep}", "-o", str(work / "helper"),
        )
        (work / "App").mkdir()
        (work / "App/App.csproj").write_text(PROJECT)
        (work / "App/Program.cs").write_text(PROGRAM)
        build(work / "App", "-c", "Debug", "-o", str(work / "out"))
        assembly = work / "out/App.dll"

        adapter = Adapter(debugger)
        try:
            capabilities = adapter.request("initialize", {"adapterID": "coreclr"})
            assert capabilities.get("supportsMinkHotReload") is True, capabilities
            adapter.request(
                "launch", {"program": str(assembly), "cwd": str(work / "out"), "minkHotReload": True, "env": {}}
            )
            adapter.request("configurationDone")
            adapter.wait_output("before-apply")
            assert adapter.log_category == "console", adapter.log_category
            app_pid = int(adapter.output.split()[1])

            delta = make_delta(work / "helper/MinkHotReloadDelta.dll", roslyn, assembly, work / "App/Program.cs")
            paths = {"modulePath": str(assembly)}
            for argument, field in (
                ("metadataPath", "metadata_delta_b64"),
                ("ilPath", "il_delta_b64"),
                ("pdbPath", "pdb_delta_b64"),
                ("lineUpdatesPath", "line_updates_b64"),
            ):
                path = work / argument
                encoded = delta.get(field)
                path.write_bytes(base64.b64decode(encoded) if encoded else struct.pack("<I", 0))
                paths[argument] = str(path)
            applied = adapter.request("minkApplyDeltas", paths)
            assert applied.get("codeApplied") and applied.get("symbolsApplied"), applied
            assert applied.get("resumed") and applied.get("handlersRun"), applied
            adapter.wait_output("after-apply")

            adapter.request("disconnect", {"terminateDebuggee": True})
            adapter.process.wait(TIMEOUT)
            try:
                os.kill(app_pid, 0)
            except ProcessLookupError:
                pass
            else:
                os.kill(app_pid, 9)
                raise AssertionError("the application was left running after disconnect")
        finally:
            adapter.process.kill()
    print("smoke test passed")


if __name__ == "__main__":
    main()
