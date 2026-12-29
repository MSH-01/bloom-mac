#!/usr/bin/env python3
"""Pretends to be the camera's Wi-Fi server. Usage: fake_camera.py FOLDER_OF_JPEGS [PORT]
Run the app with GR_FAKE=127.0.0.1:PORT. FLAKY=1 cuts every third original short."""
import json, os, sys, time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import urlsplit, parse_qs
folder, port = sys.argv[1], int(sys.argv[2]) if len(sys.argv) > 2 else 8765
names = sorted(f for f in os.listdir(folder) if f.endswith(".JPG"))
flaky, served = os.environ.get("FLAKY"), 0

class Camera(BaseHTTPRequestHandler):
    def log_message(self, *a): pass
    def reply(self, data, kind, code=200, cut=False):
        self.send_response(code); self.send_header("Content-Type", kind)
        self.send_header("Content-Length", str(len(data))); self.end_headers()
        self.wfile.write(data[:len(data) // 2] if cut else data)
        if cut: self.close_connection = True
    def do_GET(self):
        global served
        u = urlsplit(self.path); q = parse_qs(u.query); parts = u.path.strip("/").split("/")
        if u.path == "/v1/photos":
            if q.get("storage") == ["in"]:
                return self.reply(b'{"errCode":200,"dirs":[]}', "application/json")
            files = [n for f in names for n in (f[:-4] + ".DNG", f)]
            return self.reply(json.dumps({"errCode": 200, "dirs": [{"name": "100RICOH", "files": files}]}).encode(), "application/json")
        f = os.path.join(folder, os.path.basename(parts[-1])[:-4] + ".JPG")
        if len(parts) == 4 and os.path.exists(f):
            data = open(f, "rb").read()
            if "size" in q: return self.reply(data, "image/jpeg")
            time.sleep(0.2); served += 1
            return self.reply(data, "image/jpeg", cut=bool(flaky) and served % 3 == 1)
        self.reply(b'{"errCode":404}', "application/json", 404)
ThreadingHTTPServer(("127.0.0.1", port), Camera).serve_forever()
