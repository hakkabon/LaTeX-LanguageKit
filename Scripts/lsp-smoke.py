#!/usr/bin/env python3
"""Exercise the built server through actual pipes; no third-party client needed."""
import json
import os
from pathlib import Path
import select
import subprocess
import sys
import tempfile


def frame(message):
    body = json.dumps(message, ensure_ascii=False).encode("utf-8")
    return f"Content-Length: {len(body)}\r\n\r\n".encode("ascii") + body


def run(executable):
    with tempfile.TemporaryDirectory() as directory:
        folder = Path(directory)
        root, bib = folder / "main.tex", folder / "refs.bib"
        bib.write_text("@book{old,title={Disk}}", encoding="utf-8")
        source = "\\bibliography{refs}\n😀 \\cite{new}\n\\textbf{open"
        process = subprocess.Popen([executable, "--stdio"], stdin=subprocess.PIPE,
                                   stdout=subprocess.PIPE, stderr=subprocess.PIPE, bufsize=0)
        counter = 0

        def receive():
            def read(count):
                result = b""
                while len(result) < count:
                    ready, _, _ = select.select([process.stdout], [], [], 10)
                    if not ready:
                        raise AssertionError("Server did not respond while stdin remained open")
                    data = os.read(process.stdout.fileno(), count - len(result))
                    if not data:
                        raise AssertionError("Server closed stdout prematurely")
                    result += data
                return result
            header = b""
            while not header.endswith(b"\r\n\r\n"):
                header += read(1)
                assert len(header) <= 8192, "Unframed output on stdout"
            length = int(header.decode("ascii").split(":", 1)[1].strip())
            return json.loads(read(length))

        def request(method, params=None, fragmented=False):
            nonlocal counter
            counter += 1
            wire = frame({"jsonrpc": "2.0", "id": counter, "method": method, "params": params or {}})
            if fragmented:
                for byte in wire:
                    process.stdin.write(bytes([byte]))
            else:
                process.stdin.write(wire)
            notifications = []
            while True:
                message = receive()
                if message.get("id") == counter:
                    return message, notifications
                notifications.append(message)

        def notify(method, params):
            process.stdin.write(frame({"jsonrpc": "2.0", "method": method, "params": params}))
            # An unsupported request is a protocol barrier, without adding a
            # test-only method or requiring a timing-dependent sleep.
            response, events = request("smoke/barrier")
            assert response["error"]["code"] == -32601
            return events

        def diagnostics(events, uri):
            matches = [event["params"]["diagnostics"] for event in events
                       if event.get("method") == "textDocument/publishDiagnostics"
                       and event["params"]["uri"] == uri]
            assert matches, f"No diagnostics publication for {uri}"
            return matches[-1]

        try:
            initialized, _ = request("initialize", {"capabilities": {}}, fragmented=True)
            assert initialized["result"]["capabilities"]["positionEncoding"] == "utf-16"
            events = notify("textDocument/didOpen", {"textDocument": {
                "uri": root.as_uri(), "languageId": "latex", "version": 1, "text": source}})
            assert any("Unresolved citation" in d["message"] for d in diagnostics(events, root.as_uri()))
            events = notify("textDocument/didOpen", {"textDocument": {
                "uri": bib.as_uri(), "languageId": "bibtex", "version": 1,
                "text": "😀\n@book{new,title={Buffer}}"}})
            assert all("Unresolved citation" not in d["message"] for d in diagnostics(events, root.as_uri()))
            events = notify("textDocument/didChange", {
                "textDocument": {"uri": root.as_uri(), "version": 2}, "contentChanges": [
                    {"range": {"start": {"line": 2, "character": 12}, "end": {"line": 2, "character": 12}}, "text": "}"},
                    {"range": {"start": {"line": 1, "character": 0}, "end": {"line": 1, "character": 2}}, "text": "日本語"}]})
            assert diagnostics(events, root.as_uri()) == []
            events = notify("textDocument/didChange", {
                "textDocument": {"uri": bib.as_uri(), "version": 2},
                "contentChanges": [{"text": "😀\n@book{new,title={Buffer"}]})
            assert diagnostics(events, bib.as_uri()), "Missing BibTeX delimiter diagnostics"
            assert diagnostics(events, root.as_uri()) == [], "Recovery lost a usable citation key"
            target, _ = request("textDocument/definition", {
                "textDocument": {"uri": root.as_uri()}, "position": {"line": 1, "character": 10}})
            assert target["result"]["uri"] == bib.as_uri()
            assert target["result"]["range"] == {
                "start": {"line": 1, "character": 6}, "end": {"line": 1, "character": 9}}
            events = notify("textDocument/didClose", {"textDocument": {"uri": bib.as_uri()}})
            assert any("Unresolved citation" in d["message"] for d in diagnostics(events, root.as_uri()))
            events = notify("textDocument/didClose", {"textDocument": {"uri": root.as_uri()}})
            assert diagnostics(events, root.as_uri()) == []
            assert diagnostics(events, bib.as_uri()) == []
            stopped, _ = request("shutdown")
            assert stopped["result"] is None
            process.stdin.write(frame({"jsonrpc": "2.0", "method": "exit"}))
            process.stdin.close()
            assert process.wait(timeout=10) == 0
            assert process.stderr.read() == b"", "Unexpected stderr on valid session"
        finally:
            if process.poll() is None:
                process.kill()
                process.wait()
        malformed = subprocess.run([executable], input=b"Content-Length: -1\r\n\r\n", capture_output=True, timeout=10)
        assert malformed.returncode != 0 and malformed.stdout == b"" and malformed.stderr
        abrupt = subprocess.run([executable], input=frame({"jsonrpc": "2.0", "method": "exit"}), capture_output=True, timeout=10)
        assert abrupt.returncode == 1 and abrupt.stdout == b""
    print("Passed stdio LSP workflow: framing, live edits, recovery, citations, close, shutdown and malformed input")


if __name__ == "__main__":
    if len(sys.argv) != 2:
        sys.exit("Usage: python3 Scripts/lsp-smoke.py /absolute/path/to/latex-language-server")
    run(str(Path(sys.argv[1]).resolve()))
