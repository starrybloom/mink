#!/usr/bin/env python3
"""Deterministic fake stdio LSP server for companion routing tests.

Reads Content-Length framed JSON-RPC from stdin and writes framed responses on
stdout. Diagnostics are published synchronously after didOpen/didChange: any
document containing "broken" or "recieve" yields one diagnostic, everything
else yields an empty report. The message names the server (YAML, JSON, TS, ...)
so isolation between providers is observable.
"""

import json
import os
import sys

stdin = sys.stdin.buffer
stdout = sys.stdout.buffer
command = os.path.basename(sys.argv[0])


def read_message():
    headers = {}
    while True:
        line = stdin.readline()
        if not line:
            return None
        if line in (b"\r\n", b"\n"):
            break
        try:
            name, value = line.decode("utf-8").split(":", 1)
        except ValueError:
            continue
        headers[name.strip().lower()] = value.strip()
    length = int(headers.get("content-length", "0"))
    body = b""
    while len(body) < length:
        chunk = stdin.read(length - len(body))
        if not chunk:
            return None
        body += chunk
    return json.loads(body.decode("utf-8"))


def write_message(payload):
    body = json.dumps(payload, separators=(",", ":")).encode("utf-8")
    stdout.write(
        b"Content-Length: " + str(len(body)).encode("ascii") + b"\r\n\r\n" + body
    )
    stdout.flush()


def source_name():
    if "yaml" in command:
        return "Fake YAML"
    if "json" in command:
        return "Fake JSON"
    if "html" in command:
        return "Fake HTML"
    if "css" in command:
        return "Fake CSS"
    return "Fake TS"


def publish(uri, version, text):
    diagnostics = []
    if "broken" in text or "recieve" in text:
        diagnostics.append(
            {
                "range": {
                    "start": {"line": 0, "character": 0},
                    "end": {"line": 0, "character": 5},
                },
                "severity": 1,
                "code": "FAKE001",
                "source": source_name(),
                "message": source_name() + " issue",
            }
        )
    write_message(
        {
            "jsonrpc": "2.0",
            "method": "textDocument/publishDiagnostics",
            "params": {
                "uri": uri,
                "version": version,
                "diagnostics": diagnostics,
            },
        }
    )


exit_marker = os.environ.get("MINK_FAKE_LSP_EXIT_MARKER")

while True:
    message = read_message()
    if message is None:
        break
    method = message.get("method")
    params = message.get("params") or {}
    if method == "initialize":
        write_message(
            {
                "jsonrpc": "2.0",
                "id": message.get("id"),
                "result": {"capabilities": {"textDocumentSync": 1}},
            }
        )
    elif method == "initialized":
        pass
    elif method == "textDocument/didOpen":
        document = params.get("textDocument", {})
        publish(
            document.get("uri", ""),
            document.get("version"),
            document.get("text", ""),
        )
    elif method == "textDocument/didChange":
        document = params.get("textDocument", {})
        changes = params.get("contentChanges", [])
        text = changes[-1].get("text", "") if changes else ""
        publish(document.get("uri", ""), document.get("version"), text)
    elif method == "textDocument/didClose":
        document = params.get("textDocument", {})
        publish(document.get("uri", ""), None, "")
    elif method == "shutdown":
        write_message({"jsonrpc": "2.0", "id": message.get("id"), "result": None})
    elif method == "exit":
        if exit_marker:
            try:
                with open(exit_marker, "w", encoding="utf-8") as handle:
                    handle.write("exit")
            except OSError:
                pass
        break
    elif "id" in message:
        write_message(
            {
                "jsonrpc": "2.0",
                "id": message.get("id"),
                "error": {"code": -32601, "message": "Method not found"},
            }
        )
