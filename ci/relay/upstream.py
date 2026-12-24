"""A stand-in PC for ci/relay/main.swift: fixed answers the relay must hand on unchanged. Usage: upstream.py <port>"""
import sys
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

BIG = bytes((i * 7 + (i >> 8)) & 255 for i in range(1 << 16)) * 160  # 10 MB


class H(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def log_message(self, *a):
        pass

    def out(self, code, body, ctype, extra=()):
        self.send_response(code)
        self.send_header("Content-Type", ctype)
        self.send_header("Content-Length", str(len(body)))
        for k, v in extra:
            self.send_header(k, v)
        self.end_headers()
        if self.command == "GET":
            self.wfile.write(body)

    def do_HEAD(self):
        self.do_GET()

    def do_GET(self):
        p = self.path
        if p == "/tvs/a/index.m3u8?t=2.1&live=1":
            return self.out(200, b"#EXTM3U\n#EXTINF:4,\ns0.ts\n", "application/vnd.apple.mpegurl", [("Cache-Control", "no-cache")])
        if p == "/tvs/a/big.ts":
            r = self.headers.get("Range")
            if r:
                a, b = (int(x) for x in r[6:].split("-"))
                return self.out(206, BIG[a:b + 1], "video/mp2t", [("Content-Range", f"bytes {a}-{b}/{len(BIG)}")])
            return self.out(200, BIG, "video/mp2t")
        if p == "/tvs/a/agent.ts":
            return self.out(200, (self.headers.get("User-Agent") or "").encode(), "video/mp2t")
        if p == "/tvs/a/slow.ts":  # the first half at once, the rest 2 s later: the relay must not hold it back
            self.send_response(200)
            self.send_header("Content-Type", "video/mp2t")
            self.send_header("Content-Length", "200000")
            self.end_headers()
            self.wfile.write(b"a" * 100000)
            self.wfile.flush()
            time.sleep(2)
            self.wfile.write(b"b" * 100000)
            return
        if p == "/tvs/a/cut.ts":  # the PC goes away half way
            self.send_response(200)
            self.send_header("Content-Length", "200000")
            self.end_headers()
            self.wfile.write(b"a" * 50000)
            self.close_connection = True
            return
        if p.startswith("/rec/delete"):
            return self.out(200, b"DELETED", "application/json")  # must never be reached through the relay
        self.out(404, b"{}", "application/json")


ThreadingHTTPServer.daemon_threads = True
ThreadingHTTPServer(("127.0.0.1", int(sys.argv[1])), H).serve_forever()
