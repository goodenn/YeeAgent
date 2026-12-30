#!/usr/bin/env python3
"""Disposable, local-only profile isolation fixture. Never enter real credentials."""
import argparse
import http.server
import ssl
from pathlib import Path

PAGE = Path(__file__).with_name("index.html").read_bytes()

class Handler(http.server.BaseHTTPRequestHandler):
    def log_message(self, *args):
        pass  # never log headers, cookies or account data

    def do_GET(self):
        path = self.path.split("?", 1)[0]
        if path not in ("/", "/challenge", "/limited", "/popup"):
            self.send_error(404)
            return
        status = {"/challenge": 403, "/limited": 429}.get(path, 200)
        body = PAGE if status == 200 else b"<h1>Security check - test fixture only</h1><p>No real account or verification is needed.</p>"
        self.send_response(status)
        self.send_header("Content-Type", "text/html; charset=utf-8")
        self.send_header("Cache-Control", "no-store")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

def main():
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument("--bind", default="127.0.0.1")
    p.add_argument("--port", type=int, default=8765)
    p.add_argument("--cert")
    p.add_argument("--key")
    args = p.parse_args()
    if args.bind not in ("127.0.0.1", "localhost", "::1") and not (args.cert and args.key):
        p.error("For LAN use, supply a locally trusted HTTPS certificate and key.")
    if bool(args.cert) != bool(args.key):
        p.error("Supply both --cert and --key.")
    server = http.server.ThreadingHTTPServer((args.bind, args.port), Handler)
    if args.cert:
        context = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
        context.load_cert_chain(args.cert, args.key)
        server.socket = context.wrap_socket(server.socket, server_side=True)
    print(f"Dummy test server: {'https' if args.cert else 'http'}://{args.bind}:{args.port}", flush=True)
    server.serve_forever()

if __name__ == "__main__":
    main()
