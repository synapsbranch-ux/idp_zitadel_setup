# Dev/test stand-in for the Resend API: accepts POST /emails in Resend's format and forwards
# the message to Mailpit's send API, so HTTPS-mode emails land in the same Mailpit inbox.
import json, os, urllib.request
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

MAILPIT = os.environ.get("MAILPIT_URL", "http://mailpit:8025")

class Handler(BaseHTTPRequestHandler):
    def do_POST(self):
        if self.path != "/emails" or not self.headers.get("Authorization", "").startswith("Bearer "):
            return self.reply(401, {"name": "missing_api_key"})
        msg = json.loads(self.rfile.read(int(self.headers["Content-Length"])))
        name, _, addr = msg["from"].rpartition("<")
        out = {"From": {"Email": addr.rstrip(">").strip() or msg["from"], "Name": name.strip()},
               "To": [{"Email": t} for t in msg["to"]], "Subject": msg["subject"],
               "HTML": msg.get("html", ""), "Text": msg.get("text", ""),
               "Headers": {"X-Idempotency-Key": self.headers.get("Idempotency-Key", "")}}
        req = urllib.request.Request(MAILPIT + "/api/v1/send", json.dumps(out).encode(), {"Content-Type": "application/json"})
        with urllib.request.urlopen(req, timeout=5) as r:
            self.reply(200, {"id": json.load(r).get("ID", "mock")})

    def reply(self, status, body):
        self.send_response(status)
        self.send_header("Content-Type", "application/json")
        self.end_headers()
        self.wfile.write(json.dumps(body).encode())

    def log_message(self, *args):
        pass

ThreadingHTTPServer(("0.0.0.0", 8080), Handler).serve_forever()
