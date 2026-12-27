"""Types into real Codex on a pty and reports which messages it sent.

Usage: codex_input.py DIR, an empty throwaway folder. See codex-input.sh.
"""
import fcntl
import json
import os
import pty
import struct
import sys
import termios
import threading
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

TRIES = 3
PAUSE = 0.2  # seconds; the pause of KeyBytes and typing.rs
LINE = "fix the login test " * 16
received = []


class Model(BaseHTTPRequestHandler):
    """Answers every request with "ok" and keeps the user's texts."""

    def log_message(self, *args):
        pass

    def do_GET(self):
        body = b'{"models":[],"data":[]}'
        self.send_response(200)
        self.send_header("content-length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def do_POST(self):
        body = json.loads(self.rfile.read(int(self.headers["content-length"])))
        for item in body.get("input", []):
            if item.get("role") == "user":
                received.extend(c.get("text", "") for c in item["content"])
        self.send_response(200)
        self.send_header("content-type", "text/event-stream")
        self.end_headers()
        message = {"type": "message", "role": "assistant", "id": "m",
                   "content": [{"type": "output_text", "text": "ok"}]}
        usage = {"input_tokens": 1, "output_tokens": 1, "total_tokens": 2}
        for event in (
            {"type": "response.created", "response": {"id": "r"}},
            {"type": "response.output_item.done", "output_index": 0, "item": message},
            {"type": "response.completed", "response": {"id": "r", "usage": usage}},
        ):
            self.wfile.write(f"event: {event['type']}\ndata: {json.dumps(event)}\n\n".encode())


def start(root, port, options):
    home, work = os.path.join(root, "home"), os.path.join(root, "work")
    os.makedirs(home)
    os.makedirs(work)
    with open(os.path.join(home, "config.toml"), "w") as f:
        f.write(f'''model = "stand-in"
model_provider = "local"
check_for_update_on_startup = false
[model_providers.local]
name = "local"
base_url = "http://127.0.0.1:{port}/v1"
wire_api = "responses"
[projects."{work}"]
trust_level = "trusted"
''')
    env = dict(os.environ, CODEX_HOME=home, TERM="xterm-256color")
    pid, fd = pty.fork()
    if pid == 0:
        os.chdir(work)
        os.execvpe("codex", ["codex", *options], env)
    fcntl.ioctl(fd, termios.TIOCSWINSZ, struct.pack("HHHH", 40, 120, 0, 0))
    threading.Thread(target=answer_queries, args=(fd,), daemon=True).start()
    return pid, fd


def answer_queries(fd):
    """Codex asks for the cursor and the terminal's kind when it starts."""
    while True:
        try:
            data = os.read(fd, 65536)
        except OSError:
            return
        if not data:
            return
        if b"\x1b[6n" in data:
            os.write(fd, b"\x1b[1;1R")
        if b"\x1b[c" in data:
            os.write(fd, b"\x1b[?62c")


def arrived(mark, seconds):
    end = time.time() + seconds
    while time.time() < end:
        for text in list(received):
            if mark in text:
                return text
        time.sleep(0.02)
    return None


def marked(text):
    return b"\x1b[200~" + text.encode() + b"\x1b[201~"


CASES = (
    ("12 characters, Return in the same write", lambda m: [(m + " fix it\r").encode()]),
    ("300 characters, then Return", lambda m: [(m + LINE).encode(), b"\r"]),
    ("300 characters marked, then Return", lambda m: [marked(m + LINE), b"\r"]),
    ("3 lines marked, then Return", lambda m: [marked(m + " a\nb\nc"), b"\r"]),
)


def main():
    root = os.path.realpath(sys.argv[1])
    server = ThreadingHTTPServer(("127.0.0.1", 0), Model)
    threading.Thread(target=server.serve_forever, daemon=True).start()
    for name, options in (("default", []), ("guess off", ["-c", "tui.disable_paste_burst=true"])):
        pid, fd = start(os.path.join(root, name.replace(" ", "-")), server.server_port, options)
        time.sleep(6)
        for case, (label, writes) in enumerate(CASES):
            sent = 0
            for n in range(TRIES):
                mark = f"{name[0]}{case}n{n}Z"
                for i, write in enumerate(writes(mark)):
                    time.sleep(PAUSE if i else 0)
                    os.write(fd, write)
                text = arrived(mark, 1.5)
                if text and (case != 3 or text.strip() == mark + " a\nb\nc"):
                    sent += 1
                elif not text:
                    # Empties the composer for the next try.
                    os.write(fd, b"\r")
                    arrived(mark, 3)
                time.sleep(0.4)
            print(f"{name:10} {label:42} sent {sent}/{TRIES}", flush=True)
        os.kill(pid, 9)


main()
