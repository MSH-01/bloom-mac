#!/usr/bin/env python3
"""Pretends to be the camera's Wi-Fi server. Usage: fake_camera.py FOLDER_OF_JPEGS [PORT]
Run the app with GR_FAKE=127.0.0.1:PORT. Faults, from the environment:
  FLAKY=1    cuts every third original short      HTML=1  answers originals with an error page
  NOCARD=1   the card's listing fails             SHIFT=N serves photo i+N under photo i's name (numbering restarted)"""
import json, os, sys, time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import urlsplit, parse_qs
folder, port = sys.argv[1], int(sys.argv[2]) if len(sys.argv) > 2 else 8765
names = sorted(f for f in os.listdir(folder) if f.endswith(".JPG"))
on = lambda k: bool(os.environ.get(k))
shift, served = int(os.environ.get("SHIFT", 0)), 0

def body(name):
    stem = os.path.basename(name)[:-4] + ".JPG"
    if stem not in names: return None
    data = open(os.path.join(folder, names[(names.index(stem) + shift) % len(names)]), "rb").read()
    return b"II*\0" + data if name.endswith(".DNG") else data

class Camera(BaseHTTPRequestHandler):
    def log_message(self, *a): pass
    def reply(self, data, kind, code=200, cut=False):
        self.send_response(code); self.send_header("Content-Type", kind)
        self.send_header("Content-Length", str(len(data))); self.end_headers()
        self.wfile.write(data[:len(data) // 2] if cut else data)
        if cut: self.close_connection = True
    def json(self, d, code=200): self.reply(json.dumps(d).encode(), "application/json", code)
    def do_GET(self):
        global served
        u = urlsplit(self.path); q = parse_qs(u.query); parts = u.path.strip("/").split("/")
        if u.path == "/v1/photos":
            if on("NOCARD") and q.get("storage") == ["sd1"]: return self.json({"errCode": 500}, 500)
            inner = q.get("storage") == ["in"]
            show = (names[:2] if on("NOCARD") else []) if inner else names
            return self.json({"errCode": 200, "dirs": [{"name": "100RICOH", "files": [n for f in show for n in (f[:-4] + ".DNG", f)]}]})
        data = body(parts[3]) if len(parts) >= 4 else None
        if data is None: return self.json({"errCode": 404}, 404)
        if parts[4:] == ["info"]: return self.json({"errCode": 200, "size": len(data)})
        if "size" in q: return self.reply(data[4:] if parts[3].endswith(".DNG") else data, "image/jpeg")
        time.sleep(0.1); served += 1
        if on("HTML"): return self.reply(b"<html><body>Camera busy</body></html>", "text/html")
        self.reply(data, "image/jpeg", cut=on("FLAKY") and served % 3 == 1)
ThreadingHTTPServer(("127.0.0.1", port), Camera).serve_forever()
