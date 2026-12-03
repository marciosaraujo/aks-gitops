"""Tiny web app for the AKS lab. Standard library only, so it needs no image build."""
import json
import os
import signal
import sys
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

SECRET_FILE = os.environ.get("SECRET_FILE", "/mnt/secrets/demo")


def secret_loaded():
    """Reports that the Key Vault secret is mounted, never its value."""
    try:
        with open(SECRET_FILE) as file:
            return bool(file.read())
    except OSError:
        return False


class Handler(BaseHTTPRequestHandler):
    timeout = 10

    def do_GET(self):
        if self.path == "/healthz":
            self.reply(200, {"status": "ok"})
        elif self.path == "/":
            self.reply(200, {
                "pod": os.environ.get("POD_NAME", ""),
                "node": os.environ.get("NODE_NAME", ""),
                "zone": os.environ.get("ZONE", ""),
                "secret_loaded": secret_loaded(),
            })
        else:
            self.reply(404, {"error": "not found"})

    def reply(self, status, body):
        payload = json.dumps(body).encode() + b"\n"
        self.send_response(status)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(payload)))
        self.end_headers()
        self.wfile.write(payload)


if __name__ == "__main__":
    # As PID 1, Python ignores SIGTERM unless told otherwise, and every rollout would wait for the kill.
    signal.signal(signal.SIGTERM, lambda *_: sys.exit(0))
    ThreadingHTTPServer(("", 8080), Handler).serve_forever()
