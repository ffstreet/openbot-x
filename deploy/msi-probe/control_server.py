import http.server
import json
import os

PUBKEY = os.environ.get("PUBKEY_FILE", "")
STATE = {"joined": None}


class Handler(http.server.BaseHTTPRequestHandler):
    def _send(self, code, body, ctype="text/plain"):
        if isinstance(body, str):
            body = body.encode()
        self.send_response(code)
        self.send_header("Content-Type", ctype)
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def do_GET(self):
        if self.path.startswith("/pubkey"):
            try:
                with open(PUBKEY) as fh:
                    self._send(200, fh.read().strip())
            except OSError as exc:
                self._send(500, "pubkey error: %s" % exc)
        elif self.path.startswith("/status"):
            self._send(200, json.dumps(STATE), "application/json")
        elif self.path.startswith("/joined"):
            self._send(200, json.dumps(STATE.get("joined")), "application/json")
        else:
            self._send(404, "not found")

    def do_POST(self):
        length = int(self.headers.get("Content-Length", 0) or 0)
        raw = self.rfile.read(length).decode("utf-8", "replace") if length else "{}"
        try:
            data = json.loads(raw)
        except ValueError:
            data = {"raw": raw}
        STATE["joined"] = data
        with open("/tmp/joined.json", "w") as fh:
            fh.write(json.dumps(data))
        self._send(200, "ok")

    def log_message(self, *args):
        pass


if __name__ == "__main__":
    http.server.HTTPServer(("0.0.0.0", int(os.environ.get("PORT", "8765"))), Handler).serve_forever()