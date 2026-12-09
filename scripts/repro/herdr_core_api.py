"""Checks herdr-core's framed API through `hc connect` (docs/findings/session-backends.md).

Starts a labelled terminal, attaches, types, resizes, reads its OSC 7501
status and events, then kills and removes it. A second one checks the first
paint of a full-screen program (terminal-modes.md), a third a clipboard write
(codex-clipboard.md). Touches no other terminal.
Python 3.9 standard library only.
"""
import json
import os
import queue
import re
import struct
import subprocess
import sys
import threading
import time

CWD = sys.argv[1]
NAME = "muxa-repro-%d" % os.getpid()
LABELS = {"muxa": "repro-%d" % os.getpid()}
SCRIPT = r"""
printf '\033]7501;state=working:app=muxa-repro\033\\'
echo ready
while read l; do
  echo "got:$l size:$(stty size)"
  [ "$l" = done ] && printf '\033]7501;state=done:app=muxa-repro\033\\'
done
"""
# A full-screen agent: the alternate screen, and the mouse reported in SGR.
# It prints the first wheel press it reads (10 bytes), in hex.
MODES_SCRIPT = r"""
stty raw -echo
printf '\033[?1049h\033[?1000h\033[?1002h\033[?1006h'
echo modes
printf 'wheel:%s\r\n' "$(dd bs=1 count=10 2>/dev/null | od -An -tx1 | tr -d ' \n')"
sleep 60
"""
WHEEL_UP = b"\x1b[<64;5;3M"
# codex-clipboard.md: a program's clipboard write, as Codex sends its copy. Base64 of
# "一行目\n二行目" (two lines, Japanese).
OSC52 = b"\x1b]52;c;5LiA6KGM55uuCuS6jOihjOebrg==\x07"
CLIPBOARD_SCRIPT = r"""
read l
printf '\033]52;c;5LiA6KGM55uuCuS6jOihjOebrg==\007'
echo copied
sleep 60
"""
DATA, CREDIT, CLOSE, RESIZE = 0, 1, 2, 3

proc = subprocess.Popen(["hc", "connect"], stdin=subprocess.PIPE, stdout=subprocess.PIPE)
frames = queue.Queue()
replies = {}
streams = {}
next_id = [1]
failures = []


def check(ok, fact):
    print(("PASS  " if ok else "FAIL  ") + fact)
    if not ok:
        failures.append(fact)


def send_frame(channel, kind, payload):
    proc.stdin.write(struct.pack("<IBI", channel, kind, len(payload)) + payload)
    proc.stdin.flush()


def reader():
    while True:
        head = proc.stdout.read(9)
        if len(head) < 9:
            frames.put(None)
            return
        channel, kind, size = struct.unpack("<IBI", head)
        frames.put((channel, kind, proc.stdout.read(size)))


def pump(wait):
    try:
        frame = frames.get(timeout=wait)
    except queue.Empty:
        return
    if frame is None:
        raise SystemExit("FAIL  hc connect closed the connection")
    channel, kind, data = frame
    if channel == 0 and kind == DATA:
        msg = json.loads(data)
        if msg.get("id") is not None:
            replies[msg["id"]] = msg
        return
    stream = streams.setdefault(channel, {"bytes": bytearray(), "close": None})
    if kind == DATA:
        stream["bytes"] += data
        send_frame(channel, CREDIT, struct.pack("<I", len(data)))
    elif kind == CLOSE:
        stream["close"] = json.loads(data or b"{}")


def drain(seconds):
    end = time.time() + seconds
    while time.time() < end:
        pump(0.05)


def call(method, params, timeout=10.0):
    rid = next_id[0]
    next_id[0] += 1
    body = {"jsonrpc": "2.0", "id": rid, "method": method, "params": params}
    send_frame(0, DATA, json.dumps(body).encode())
    end = time.time() + timeout
    while time.time() < end:
        pump(0.05)
        if rid in replies:
            reply = replies.pop(rid)
            if "error" in reply:
                raise SystemExit("FAIL  %s: %s" % (method, reply["error"]))
            return reply["result"]
    raise SystemExit("FAIL  %s timed out" % method)


def wait_for(channel, needle, seconds=5.0):
    end = time.time() + seconds
    while needle not in streams.get(channel, {}).get("bytes", b"") and time.time() < end:
        pump(0.01)
    return needle in streams.get(channel, {}).get("bytes", b"")


def decset(data, mode):
    """Whether DEC private `mode` is on after `data`: the last `ESC [ ? Pm h` or `l` naming it wins."""
    on = False
    for params, final in re.findall(rb"\x1b\[\?([0-9;]+)([hl])", data):
        if str(mode).encode() in params.split(b";"):
            on = final == b"h"
    return on


def check_modes():
    """terminal-modes.md: does a first paint set the program's mouse modes again?"""
    name = NAME + "-m"
    call("terminal.run", {"argv": ["sh", "-c", MODES_SCRIPT], "name": name, "cwd": CWD,
                          "labels": LABELS, "no_parent": True, "no_notify": True})
    try:
        drain(0.5)
        ch = call("terminal.attach", {"terminal": name, "cols": 100, "rows": 30, "history": 0})["channel"]
        drain(1.0)
        paint = bytes(streams.get(ch, {}).get("bytes", b""))
        check(decset(paint, 1049), "the first paint of an alternate-screen program enters the alternate screen")
        check(decset(paint, 1000) and decset(paint, 1006),
              "the mouse modes are on at the end of the first paint (1000, 1006)")
        send_frame(ch, DATA, WHEEL_UP)
        check(wait_for(ch, b"wheel:" + WHEEL_UP.hex().encode()),
              "an SGR wheel press sent as DATA reaches the program unchanged")
    finally:
        try:
            call("terminal.kill", {"terminal": name}, timeout=3)
            drain(0.5)
            call("terminal.rm", {"terminal": name}, timeout=3)
        except SystemExit:
            pass


def check_clipboard():
    """codex-clipboard.md: OSC 52 reaches a live viewer, and a later first paint leaves it out."""
    name = NAME + "-c"
    call("terminal.run", {"argv": ["sh", "-c", CLIPBOARD_SCRIPT], "name": name, "cwd": CWD,
                          "labels": LABELS, "no_parent": True, "no_notify": True})
    try:
        drain(0.5)
        ch = call("terminal.attach", {"terminal": name, "cols": 100, "rows": 30, "history": 0})["channel"]
        drain(0.5)
        send_frame(ch, DATA, b"go\r")
        check(wait_for(ch, b"copied") and OSC52 in bytes(streams[ch]["bytes"]),
              "a program's OSC 52 reaches the attached viewer unchanged")
        again = call("terminal.attach", {"terminal": name, "cols": 100, "rows": 30, "history": 50})["channel"]
        drain(1.0)
        check(b"\x1b]52" not in bytes(streams.get(again, {}).get("bytes", b"")),
              "a later attach's first paint leaves the OSC 52 out")
    finally:
        try:
            call("terminal.kill", {"terminal": name}, timeout=3)
            drain(0.5)
            call("terminal.rm", {"terminal": name}, timeout=3)
        except SystemExit:
            pass


def main():
    hello = {"jsonrpc": "2.0", "id": 0, "method": "hello", "params": {"generation": 1, "framed": True}}
    proc.stdin.write((json.dumps(hello) + "\n").encode())
    proc.stdin.flush()
    result = json.loads(proc.stdout.readline()).get("result", {})
    print("hc %s" % result.get("version"))
    check("attach" in result.get("features", []) and "events" in result.get("features", []),
          "hello advertises attach and events")
    threading.Thread(target=reader, daemon=True).start()

    sub = call("events.subscribe", {"labels": LABELS})
    call("terminal.run", {"argv": ["sh", "-c", SCRIPT], "name": NAME, "cwd": CWD,
                          "labels": LABELS, "no_parent": True, "no_notify": True})
    try:
        drain(0.5)
        att = call("terminal.attach", {"terminal": NAME, "cols": 100, "rows": 30, "history": 50})
        ch = att["channel"]
        check(wait_for(ch, b"ready"), "attach sends a first paint with the current screen")
        check(b"\x1b]7501;state=working" in bytes(streams[ch]["bytes"]),
              "the first paint carries the latest OSC 7501 report")

        send_frame(ch, DATA, b"one\r")
        check(wait_for(ch, b"got:one size:30 100"), "input reaches the program; attach's size is its size")

        send_frame(ch, RESIZE, struct.pack("<HH", 120, 40))
        drain(0.3)
        send_frame(ch, DATA, b"two\r")
        check(wait_for(ch, b"got:two size:40 120"), "a RESIZE frame reaches the program")

        send_frame(ch, DATA, b"done\r")
        drain(0.5)
        got = call("terminal.get", {"terminal": NAME})
        status = got.get("status") or {}
        check(status.get("state") == "done" and status.get("app") == "muxa-repro",
              "terminal.get reports the program's OSC 7501 state")
        check(isinstance(got.get("pid"), int) and got["pid"] > 0,
              "terminal.get reports the program's pid")
        check(isinstance(got.get("status_ms"), int) and got["status_ms"] > 0,
              "terminal.get reports when the OSC 7501 state changed (status_ms)")

        call("terminal.kill", {"terminal": NAME})
        drain(1.0)
        close = streams[ch]["close"] or {}
        check(close.get("reason") == "killed", "kill closes the stream with reason killed")

        events = bytes(streams.get(sub["channel"], {}).get("bytes", b"")).decode(errors="replace")
        types = [json.loads(line).get("params", {}).get("type") for line in events.splitlines() if line.strip()]
        check(types[:1] == ["created"] and "status" in types and "size" in types,
              "events start with created, then status and size follow (%s)" % ",".join(types))

        removed = call("terminal.rm", {"terminal": NAME})
        check(bool(removed.get("removed")), "terminal.rm removes the finished terminal")

        check_modes()
        check_clipboard()
    finally:
        try:
            call("terminal.kill", {"terminal": NAME}, timeout=3)
        except SystemExit:
            pass
        try:
            call("terminal.rm", {"terminal": NAME}, timeout=3)
        except SystemExit:
            pass
        proc.stdin.close()
        proc.terminate()
    return 1 if failures else 0


if __name__ == "__main__":
    sys.exit(main())
