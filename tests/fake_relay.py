import hashlib
import json
import os
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.join(HERE, "relay_root")
TOKEN = "faketoken"


class H(BaseHTTPRequestHandler):
    def _send(self, code, body, ctype="application/octet-stream"):
        self.send_response(code)
        self.send_header("Content-Type", ctype)
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def do_GET(self):
        if self.headers.get("X-Auth") != TOKEN:
            return self._send(403, b"forbidden")
        if os.path.exists(os.path.join(ROOT, "fail")):
            return self._send(500, b"error")
        p = os.path.join(ROOT, "server.py")
        if not os.path.exists(p):
            return self._send(404, b"missing")
        try:
            self._send(200, open(p, "rb").read())
        except Exception:
            self._send(500, b"error")

    def log_message(self, *a):
        pass


if __name__ == "__main__":
    port = int(os.environ.get("RELAY_PORT", "18900"))
    ThreadingHTTPServer(("127.0.0.1", port), H).serve_forever()
