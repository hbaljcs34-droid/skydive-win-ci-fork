import argparse
import os

ap = argparse.ArgumentParser()
ap.add_argument("--build", required=True)
ap.add_argument("--port", type=int, required=True)
ap.add_argument("--out", required=True)
ap.add_argument("--mode", choices=["ok", "die"], default="ok")
a = ap.parse_args()

if a.mode == "die":
    content = "# SKYDINE fixture qui ne demarre pas\nimport sys\nsys.exit(1)\n"
else:
    content = '''# SKYDINE fixture de test Windows (aucun secret)
import hashlib
import json
import os
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

HERE = os.path.dirname(os.path.abspath(__file__))
BUILD = "%s"
PORT = %d


class H(BaseHTTPRequestHandler):
    def do_GET(self):
        if self.path.split("?")[0] == "/version":
            sv = hashlib.sha256(open(os.path.join(HERE, "server.py"), "rb").read()).hexdigest()[:16]
            b = json.dumps({"build": BUILD, "sha16": sv,
                            "agent": {"source": "control_token.txt", "len": 43}}).encode()
            ct = "application/json"
        else:
            b = b"<title>Skydive maison</title>"
            ct = "text/html"
        self.send_response(200)
        self.send_header("Content-Type", ct)
        self.send_header("Content-Length", str(len(b)))
        self.end_headers()
        self.wfile.write(b)

    def log_message(self, *a):
        pass


ThreadingHTTPServer(("127.0.0.1", PORT), H).serve_forever()
''' % (a.build, a.port)

open(a.out, "w", encoding="utf-8", newline="\n").write(content)
print(a.out)
