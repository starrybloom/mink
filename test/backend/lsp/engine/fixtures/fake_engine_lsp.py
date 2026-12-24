#!/usr/bin/env python3
"""Deterministic fake stdio LSP server for the shared engine tests.

Speaks Content-Length framed JSON-RPC over stdin/stdout and implements the
full LSP surface used by ``LanguageBackend``: initialize/capabilities, sync,
diagnostics, completion + resolve, signature help, hover, definition,
implementation, type definition, references, code actions + resolve, rename,
and formatting.

Modes are selected with ``--mode=<mode>``:

* ``full`` (default) - every capability advertised.
* ``limited`` - omits implementation, typeDefinition, references, rename and
  formatting capabilities.
* ``pull-tsgo`` - sends a string-ID server request after initialized, uses
  ``diagnosticProvider`` pull diagnostics (no ``publishDiagnostics``), and
  rejects ``shutdown`` if ``params`` is present.
* ``malformed`` - answers initialize then writes a malformed frame.
* ``exit-early`` - exits before reading anything.

Optional ``--log=<path>`` appends JSON lines for every received message.
The server also records its argv to ``mink-fake-lsp-argv.txt`` in the current
working directory so tests can assert exact launch arguments.
"""

import json
import os
import sys
import threading
import time

stdin = sys.stdin.buffer
stdout = sys.stdout.buffer

argv = list(sys.argv)
command = os.path.basename(argv[0]) if argv else ""
mode = "full"
log_path = None
for argument in argv[1:]:
    if argument.startswith("--mode="):
        mode = argument.split("=", 1)[1]
    elif argument.startswith("--log="):
        log_path = argument.split("=", 1)[1]

write_lock = threading.Lock()
log_lock = threading.Lock()
docs = {}
docs_lock = threading.Lock()


def record_argv():
    try:
        with open("mink-fake-lsp-argv.txt", "w", encoding="utf-8") as handle:
            json.dump(argv, handle)
    except OSError:
        pass


def log(entry):
    if not log_path:
        return
    try:
        with log_lock:
            with open(log_path, "a", encoding="utf-8") as handle:
                handle.write(json.dumps(entry, separators=(",", ":")) + "\n")
    except OSError:
        pass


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


def write_raw(data):
    with write_lock:
        try:
            stdout.write(data)
            stdout.flush()
        except OSError:
            pass


def write_message(payload):
    body = json.dumps(payload, separators=(",", ":")).encode("utf-8")
    write_raw(
        b"Content-Length: " + str(len(body)).encode("ascii") + b"\r\n\r\n" + body
    )


def write_result(message_id, result):
    write_message({"jsonrpc": "2.0", "id": message_id, "result": result})


def write_error(message_id, code, message):
    write_message(
        {
            "jsonrpc": "2.0",
            "id": message_id,
            "error": {"code": code, "message": message},
        }
    )


def source_name():
    if "sql" in command:
        return "SQL"
    if "tsgo" in command:
        return "TypeScript"
    if "yaml" in command:
        return "YAML"
    if "json" in command:
        return "JSON"
    return "Fake"


def span(start_line, start_char, end_line, end_char):
    return {
        "start": {"line": start_line, "character": start_char},
        "end": {"line": end_line, "character": end_char},
    }


def line_span(line, start, end):
    return span(line, start, line, end)


def split_lines(text):
    lines = []
    starts = []
    index = 0
    start = 0
    length = len(text)
    while index < length:
        ch = text[index]
        if ch == "\r" or ch == "\n":
            lines.append(text[start:index])
            starts.append(start)
            if ch == "\r" and index + 1 < length and text[index + 1] == "\n":
                index += 2
            else:
                index += 1
            start = index
        else:
            index += 1
    lines.append(text[start:])
    starts.append(start)
    return lines, starts


def index_at(text, line, character):
    lines, starts = split_lines(text)
    if line >= len(lines):
        return len(text)
    content = lines[line]
    units = 0
    offset = 0
    for ch in content:
        width = 2 if ord(ch) > 0xFFFF else 1
        if units + width > character:
            break
        units += width
        offset += len(ch)
    return starts[line] + offset


def apply_changes(document, changes):
    text = document.get("text", "")
    for change in changes:
        if "range" in change:
            start = change["range"]["start"]
            end = change["range"]["end"]
            start_index = index_at(text, start["line"], start["character"])
            end_index = index_at(text, end["line"], end["character"])
            text = text[:start_index] + change.get("text", "") + text[end_index:]
        else:
            text = change.get("text", "")
    document["text"] = text


def publish(uri, version=None, text=None):
    with docs_lock:
        document = docs.get(uri)
    if text is None:
        text = document["text"] if document else ""
    if version is None and document:
        version = document.get("version")
    diagnostics = []
    if "broken" in text or "recieve" in text:
        diagnostics.append(
            {
                "range": span(0, 0, 0, 5),
                "severity": 1,
                "code": "FAKE001",
                "source": source_name(),
                "message": source_name() + " issue",
            }
        )
    if "warned" in text:
        diagnostics.append(
            {
                "range": span(0, 0, 0, 4),
                "severity": 2,
                "code": 42,
                "source": source_name(),
                "message": "warning item",
            }
        )
    params = {"uri": uri, "diagnostics": diagnostics}
    if version is not None:
        params["version"] = version
    write_message(
        {
            "jsonrpc": "2.0",
            "method": "textDocument/publishDiagnostics",
            "params": params,
        }
    )


def capabilities():
    caps = {
        "positionEncoding": "utf-16",
        "textDocumentSync": 2,
        "completionProvider": {
            "triggerCharacters": [".", ":"],
            "resolveProvider": True,
        },
        "hoverProvider": True,
        "signatureHelpProvider": {
            "triggerCharacters": ["(", ","],
            "retriggerCharacters": [","],
        },
        "definitionProvider": True,
        "codeActionProvider": {
            "codeActionKinds": ["quickfix"],
            "resolveProvider": True,
        },
    }
    if mode == "pull-tsgo":
        caps["codeActionProvider"] = {
            "codeActionKinds": [
                "quickfix",
                "source.organizeImports.ts",
                "source.removeUnusedImports.ts",
                "source.sortImports.ts",
                "source.fixAll.ts",
            ]
        }
        caps["diagnosticProvider"] = {
            "identifier": "typescript",
            "interFileDependencies": True,
            "workspaceDiagnostics": False,
        }
    if mode != "limited":
        caps.update(
            {
                "implementationProvider": True,
                "typeDefinitionProvider": True,
                "referencesProvider": True,
                "renameProvider": {"prepareProvider": True},
                "documentFormattingProvider": True,
                "documentRangeFormattingProvider": True,
            }
        )
    return caps


def root_uri():
    return root_uri.value


root_uri.value = "file:///"


def target_uri():
    root = root_uri.value
    if root.startswith("file://"):
        root = root[len("file://") :]
    root = root.rstrip("/")
    return "file://" + root + "/other.ts"


def current_document(uri):
    with docs_lock:
        return docs.get(uri)


def any_document():
    with docs_lock:
        for uri, document in docs.items():
            return uri, document
    return None, None


def hover_response(uri, position):
    document = current_document(uri)
    text = document["text"] if document else ""
    lines, _ = split_lines(text)
    line = position.get("line", 0)
    character = position.get("character", 0)
    line_text = lines[line] if 0 <= line < len(lines) else ""
    return {
        "contents": {
            "kind": "markdown",
            "value": "Hover %d:%d: %s" % (line, character, line_text),
        },
        "range": line_span(line, character, character + 3),
    }


def completion_items():
    return {
        "isIncomplete": False,
        "items": [
            {
                "label": "fakeSymbol",
                "kind": 6,
                "detail": "fake detail",
                "insertText": "fakeSymbol",
                "textEdit": {"range": line_span(0, 0, 2), "newText": "fakeSymbol"},
                "data": {"token": "resolve-me"},
            },
            {
                "label": "inlineSymbol",
                "kind": 6,
                "detail": "inline detail",
                "documentation": {"kind": "markdown", "value": "Inline docs"},
                "insertText": "inlineSymbol",
                "sortText": "b",
            },
        ],
    }


def code_actions():
    return [
        {
            "title": "Fix fake issue",
            "kind": "quickfix",
            "isPreferred": True,
            "data": {"token": "action-1"},
        },
        {
            "title": "Disabled action",
            "kind": "quickfix",
            "disabled": {"reason": "not available"},
            "data": {"token": "action-2"},
        },
        {
            "title": "Command only",
            "kind": "quickfix",
            "command": {"title": "Run", "command": "fake.run"},
        },
    ]


def handle_message(message):
    method = message.get("method")
    message_id = message.get("id")
    params = message.get("params") or {}
    log({"method": method, "id": message_id})

    if method == "initialize":
        root_uri.value = params.get("rootUri") or "file:///"
        write_result(message_id, {"capabilities": capabilities()})
        return True
    if method == "initialized":
        if mode == "pull-tsgo":
            write_message(
                {
                    "jsonrpc": "2.0",
                    "id": "ts1",
                    "method": "client/registerCapability",
                    "params": {"registrations": []},
                }
            )
        return True
    if method is None and "id" in message:
        log({"method": "client-response", "id": message.get("id"), "result": message.get("result")})
        return True
    if method == "textDocument/didOpen":
        document = params.get("textDocument", {})
        uri = document.get("uri", "")
        log({"method": "didOpen-language", "uri": uri, "languageId": document.get("languageId")})
        with docs_lock:
            docs[uri] = {
                "text": document.get("text", ""),
                "version": document.get("version", 0),
            }
        if mode != "pull-tsgo":
            publish(uri, document.get("version"), document.get("text", ""))
        return True
    if method == "textDocument/didChange":
        document = params.get("textDocument", {})
        uri = document.get("uri", "")
        with docs_lock:
            stored = docs.setdefault(uri, {"text": "", "version": 0})
            apply_changes(stored, params.get("contentChanges", []))
            stored["version"] = document.get("version", stored["version"])
            version = stored["version"]
            text = stored["text"]
        if mode != "pull-tsgo":
            publish(uri, version, text)
        return True
    if method == "textDocument/didClose":
        document = params.get("textDocument", {})
        uri = document.get("uri", "")
        with docs_lock:
            docs.pop(uri, None)
        if mode != "pull-tsgo":
            publish(uri, None, "")
        return True
    if method == "textDocument/diagnostic":
        uri = params.get("textDocument", {}).get("uri", "")
        document = current_document(uri)
        text = document["text"] if document else ""
        items = []
        if "broken" in text:
            items.append(
                {
                    "range": span(0, 6, 0, 7),
                    "severity": 1,
                    "code": 2322,
                    "source": "ts",
                    "message": "Type 'string' is not assignable to type 'number'.",
                }
            )
        if "missing_bar" in text:
            items.append(
                {
                    "range": span(0, 0, 0, 11),
                    "severity": 1,
                    "code": 2304,
                    "source": "ts",
                    "message": "Cannot find name 'bar'.",
                }
            )
        if "unused_import" in text:
            items.append(
                {
                    "range": span(0, 0, 0, 13),
                    "severity": 2,
                    "code": 6133,
                    "source": "ts",
                    "message": "'foo' is declared but its value is never read.",
                }
            )
        write_result(message_id, {"kind": "full", "items": items})
        return True
    if method == "shutdown":
        if mode == "pull-tsgo" and "params" in message:
            log({"method": "shutdown-had-params", "id": message_id, "params": message.get("params")})
            write_error(message_id, -32602, "InvalidParams: expected no params")
            return True
        write_result(message_id, None)
        return True
    if method == "exit":
        return False
    if not isinstance(message_id, int):
        if method == "$/cancelRequest":
            return True
        return True
    if method == "textDocument/completion":
        write_result(message_id, completion_items())
        return True
    if method == "completionItem/resolve":
        resolved = dict(params)
        resolved["detail"] = "resolved detail"
        resolved["documentation"] = {
            "kind": "markdown",
            "value": "Resolved documentation",
        }
        write_result(message_id, resolved)
        return True
    if method == "textDocument/signatureHelp":
        write_result(
            message_id,
            {
                "signatures": [
                    {
                        "label": "fn(a, b)",
                        "parameters": [{"label": "a"}, {"label": "b"}],
                    }
                ],
                "activeSignature": 0,
                "activeParameter": 1,
            },
        )
        return True
    if method == "textDocument/hover":
        if mode == "malformed":
            write_raw(b"Content-Length: 5\r\n\r\n{bad}")
            return True
        uri = params.get("textDocument", {}).get("uri", "")
        position = params.get("position", {})
        document = current_document(uri)
        text = document["text"] if document else ""
        if "norespond" in text:
            log({"method": "hover-ignored", "id": message_id})
            return True
        if "slow" in text:
            response = hover_response(uri, position)

            def delayed():
                time.sleep(0.4)
                log({"method": "hover-delayed", "id": message_id})
                write_result(message_id, response)

            threading.Thread(target=delayed, daemon=True).start()
            return True
        write_result(message_id, hover_response(uri, position))
        return True
    if method == "textDocument/definition":
        uri = params.get("textDocument", {}).get("uri", "")
        document = current_document(uri)
        text = document["text"] if document else ""
        if "nodef" in text:
            write_result(message_id, None)
        else:
            write_result(
                message_id,
                [{"uri": target_uri(), "range": line_span(2, 9, 12)}],
            )
        return True
    if method == "textDocument/implementation":
        write_result(
            message_id,
            [{"uri": target_uri(), "range": line_span(3, 0, 5)}],
        )
        return True
    if method == "textDocument/typeDefinition":
        write_result(
            message_id,
            [{"uri": target_uri(), "range": line_span(1, 0, 4)}],
        )
        return True
    if method == "textDocument/references":
        uri = params.get("textDocument", {}).get("uri", "")
        locations = [
            {"uri": uri, "range": line_span(0, 0, 3)},
            {"uri": uri, "range": line_span(0, 4, 7)},
            {"uri": uri, "range": line_span(1, 0, 3)},
            {"uri": target_uri(), "range": line_span(0, 0, 3)},
            {"uri": target_uri(), "range": line_span(2, 0, 3)},
        ]
        locations.append(dict(locations[0]))
        write_result(message_id, locations)
        return True
    if method == "textDocument/codeAction":
        log({"method": "codeAction-seen", "id": message_id})
        if mode == "pull-tsgo":
            uri = params.get("textDocument", {}).get("uri", "")
            document = current_document(uri)
            text = document["text"] if document else ""
            lines, _ = split_lines(text)
            first_line = lines[0] if lines else ""
            ctx = params.get("context", {}) or {}
            diags = ctx.get("diagnostics", []) or []
            only = ctx.get("only") or []
            actions = []
            wants_source = any(
                kind == "source" or kind.startswith("source.") for kind in only
            )
            if wants_source:
                if "unused_import" in text:
                    actions.append(
                        {
                            "title": "Organize Imports",
                            "kind": "source.organizeImports.ts",
                            "edit": {
                                "changes": {
                                    uri: [
                                        {
                                            "range": line_span(0, 0, len(first_line)),
                                            "newText": "",
                                        }
                                    ]
                                }
                            },
                        }
                    )
                    actions.append(
                        {
                            "title": "Remove Unused Imports",
                            "kind": "source.removeUnusedImports.ts",
                            "edit": {
                                "changes": {
                                    uri: [
                                        {
                                            "range": line_span(0, 0, len(first_line)),
                                            "newText": "",
                                        }
                                    ]
                                }
                            },
                        }
                    )
                    actions.append(
                        {
                            "title": "Sort Imports",
                            "kind": "source.sortImports.ts",
                            "edit": {
                                "changes": {
                                    uri: [
                                        {
                                            "range": line_span(0, 0, len(first_line)),
                                            "newText": first_line,
                                        }
                                    ]
                                }
                            },
                        }
                    )
                else:
                    actions.append(
                        {
                            "title": "Organize Imports",
                            "kind": "source.organizeImports.ts",
                            "edit": {"changes": {}},
                        }
                    )
            if any(
                isinstance(diag.get("code"), int) and diag.get("code") == 2304
                for diag in diags
            ):
                actions.append(
                    {
                        "title": 'Update import from "./b"',
                        "kind": "quickfix",
                        "isPreferred": True,
                        "edit": {
                            "changes": {
                                uri: [
                                    {
                                        "range": span(0, 0, 0, 0),
                                        "newText": "import { bar } from './b';\n",
                                    }
                                ]
                            }
                        },
                    }
                )
            write_result(message_id, actions)
            return True
        write_result(message_id, code_actions())
        return True
    if method == "codeAction/resolve":
        uri, document = any_document()
        action = dict(params)
        if uri is not None:
            action["edit"] = {
                "documentChanges": [
                    {
                        "textDocument": {
                            "uri": uri,
                            "version": document.get("version"),
                        },
                        "edits": [
                            {"range": line_span(0, 0, 6), "newText": "fixed"}
                        ],
                    }
                ]
            }
        write_result(message_id, action)
        return True
    if method == "textDocument/prepareRename":
        uri = params.get("textDocument", {}).get("uri", "")
        document = current_document(uri)
        text = document["text"] if document else ""
        if "norename" in text:
            write_result(message_id, None)
        else:
            write_result(message_id, {"range": line_span(0, 0, 6)})
        return True
    if method == "textDocument/rename":
        uri = params.get("textDocument", {}).get("uri", "")
        new_name = params.get("newName", "renamed")
        document = current_document(uri)
        version = document.get("version") if document else 0
        write_result(
            message_id,
            {
                "documentChanges": [
                    {
                        "textDocument": {"uri": uri, "version": version},
                        "edits": [
                            {"range": line_span(0, 0, 6), "newText": new_name}
                        ],
                    },
                    {
                        "textDocument": {"uri": target_uri(), "version": None},
                        "edits": [
                            {"range": line_span(1, 0, 3), "newText": new_name}
                        ],
                    },
                ]
            },
        )
        return True
    if method == "textDocument/formatting":
        write_result(
            message_id,
            [{"range": span(0, 0, 0, 0), "newText": "// formatted\n"}],
        )
        return True
    if method == "textDocument/rangeFormatting":
        write_result(
            message_id,
            [
                {"range": line_span(1, 0, 5), "newText": "INLINE"},
                {"range": line_span(0, 0, 1), "newText": "OUT"},
            ],
        )
        return True
    write_error(message_id, -32601, "Method not found")
    return True


def main():
    record_argv()
    if mode == "exit-early":
        return
    while True:
        try:
            message = read_message()
        except Exception as error:  # noqa: BLE001
            log({"method": "read-error", "id": str(error)})
            break
        if message is None:
            break
        if not handle_message(message):
            break


if __name__ == "__main__":
    main()
