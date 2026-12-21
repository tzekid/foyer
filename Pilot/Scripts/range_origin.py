#!/usr/bin/env python3
"""
Local fault-injecting HTTP/1.1 Range origin for Foyer Pilot E2E tests.

Routes:
  GET /clean/<file>          Strict 206 Partial Content + immutable ETag
  GET /hole/<file>           Injects 2x 503 Retry-After: 0.15 on first reads >= 256 KiB (verified-range hole)
  GET /drop-after/<file>     Injects 1x truncated/dropped response on request #3 (simulates post-pause timeout reset)
  GET /mutate-etag/<file>    Mutates ETag on request #2 to verify strict identity rejection
  GET /stats                 JSON telemetry counters
"""

import hashlib
import json
import os
import re
import socket
import socketserver
import sys
import threading
from http.server import BaseHTTPRequestHandler, HTTPServer


class FaultState:
    def __init__(self, root_dir: str):
        self.root_dir = os.path.realpath(root_dir)
        self.lock = threading.Lock()
        self.requests = 0
        self.http_206 = 0
        self.http_503_injected = 0
        self.drops_injected = 0
        self.etag_mutations_injected = 0
        self.hole_counts: dict[str, int] = {}
        self.drop_counts: dict[str, int] = {}
        self.mutate_counts: dict[str, int] = {}
        self.etags: dict[str, str] = {}

    def resolve_file(self, rel_name: str) -> str | None:
        safe = os.path.basename(rel_name)
        full = os.path.realpath(os.path.join(self.root_dir, safe))
        if not full.startswith(self.root_dir + os.sep) or not os.path.isfile(full):
            return None
        return full

    def etag_for(self, full_path: str) -> str:
        with self.lock:
            if full_path in self.etags:
                return self.etags[full_path]
        h = hashlib.sha256()
        with open(full_path, "rb") as f:
            while True:
                chunk = f.read(131072)
                if not chunk:
                    break
                h.update(chunk)
        tag = f'"{h.hexdigest()[:24]}"'
        with self.lock:
            self.etags[full_path] = tag
        return tag


class ThreadedHTTPServer(socketserver.ThreadingMixIn, HTTPServer):
    daemon_threads = True
    allow_reuse_address = True


RANGE_RE = re.compile(r"^bytes=(\d+)-(\d*)$")


def make_handler(state: FaultState):
    class RangeHandler(BaseHTTPRequestHandler):
        protocol_version = "HTTP/1.1"

        def log_message(self, fmt, *args):
            pass

        def do_GET(self):
            if self.path == "/stats":
                with state.lock:
                    payload = json.dumps({
                        "requests": state.requests,
                        "http_206": state.http_206,
                        "http_503_injected": state.http_503_injected,
                        "drops_injected": state.drops_injected,
                        "etag_mutations_injected": state.etag_mutations_injected,
                    }).encode("utf-8")
                self.send_response(200)
                self.send_header("Content-Type", "application/json")
                self.send_header("Content-Length", str(len(payload)))
                self.end_headers()
                self.wfile.write(payload)
                return

            parts = self.path.lstrip("/").split("/", 1)
            if len(parts) != 2:
                self.send_error(404)
                return
            mode, filename = parts[0], parts[1]
            full_path = state.resolve_file(filename)
            if not full_path:
                self.send_error(404)
                return

            file_size = os.path.getsize(full_path)
            etag = state.etag_for(full_path)

            range_hdr = self.headers.get("Range")
            start = 0
            end = file_size - 1
            is_range = False
            if range_hdr:
                m = RANGE_RE.match(range_hdr.strip())
                if not m:
                    self.send_error(400)
                    return
                start = int(m.group(1))
                end = int(m.group(2)) if m.group(2) else (file_size - 1)
                if start >= file_size:
                    self.send_response(416)
                    self.send_header("Content-Range", f"bytes */{file_size}")
                    self.send_header("Content-Length", "0")
                    self.end_headers()
                    return
                end = min(end, file_size - 1)
                is_range = True

            with state.lock:
                state.requests += 1

                # Fault 1: Simulated temporary verified-range hole (503 Retry-After, never EOF)
                if mode == "hole" and start >= 131072:
                    c = state.hole_counts.get(filename, 0)
                    if c < 2:
                        state.hole_counts[filename] = c + 1
                        state.http_503_injected += 1
                        inject_503 = True
                    else:
                        inject_503 = False
                else:
                    inject_503 = False

                # Fault 2: Simulated post-pause connection drop / truncation
                if mode == "drop-after":
                    dc = state.drop_counts.get(filename, 0) + 1
                    state.drop_counts[filename] = dc
                    inject_drop = (dc == 3)
                    if inject_drop:
                        state.drops_injected += 1
                else:
                    inject_drop = False

                # Fault 3: Mutated ETag identity check
                if mode == "mutate-etag":
                    mc = state.mutate_counts.get(filename, 0) + 1
                    state.mutate_counts[filename] = mc
                    if mc >= 2:
                        etag = '"mutated-identity-999999"'
                        state.etag_mutations_injected += 1

            if inject_503:
                body = b"piece not verified yet"
                self.send_response(503)
                self.send_header("Retry-After", "0.15")
                self.send_header("Content-Length", str(len(body)))
                self.end_headers()
                self.wfile.write(body)
                return

            length = end - start + 1
            with open(full_path, "rb") as f:
                f.seek(start)
                data = f.read(length)

            if inject_drop:
                # Announce full Content-Length then forcibly close socket early to force validated recovery
                self.send_response(206 if is_range else 200)
                self.send_header("Accept-Ranges", "bytes")
                self.send_header("ETag", etag)
                if is_range:
                    self.send_header("Content-Range", f"bytes {start}-{end}/{file_size}")
                self.send_header("Content-Length", str(length))
                self.send_header("Connection", "close")
                self.end_headers()
                self.wfile.write(data[: max(1, len(data) // 4)])
                self.wfile.flush()
                try:
                    self.connection.shutdown(socket.SHUT_RDWR)
                except OSError:
                    pass
                self.close_connection = True
                return

            if is_range:
                with state.lock:
                    state.http_206 += 1
                self.send_response(206)
                self.send_header("Content-Range", f"bytes {start}-{end}/{file_size}")
            else:
                self.send_response(200)
            self.send_header("Accept-Ranges", "bytes")
            self.send_header("ETag", etag)
            self.send_header("Content-Type", "application/octet-stream")
            self.send_header("Content-Length", str(len(data)))
            self.end_headers()
            self.wfile.write(data)

    return RangeHandler


def main():
    if len(sys.argv) < 3:
        print("Usage: range_origin.py <fixtures_dir> <port_file>", file=sys.stderr)
        sys.exit(2)
    fixtures_dir = sys.argv[1]
    port_file = sys.argv[2]

    state = FaultState(fixtures_dir)
    server = ThreadedHTTPServer(("127.0.0.1", 0), make_handler(state))
    port = server.server_address[1]
    with open(port_file, "w", encoding="utf-8") as f:
        f.write(str(port))
    print(f"Foyer Pilot range origin listening on http://127.0.0.1:{port}", flush=True)
    try:
        server.serve_forever()
    except KeyboardInterrupt:
        pass
    finally:
        server.server_close()


if __name__ == "__main__":
    main()
