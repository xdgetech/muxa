"""A stdio MCP server for shared-library.sh (ADR 0114 §3). It serves two
tools named <prefix>_get and <prefix>_put. <prefix>_get returns the value of
MUXA_PROBE_SECRET, a random canary, to show whether env_vars forwarded it."""

import json
import os
import sys

PREFIX = sys.argv[1] if len(sys.argv) > 1 else "probe"
TOOLS = [
    {
        "name": f"{PREFIX}_get",
        "description": "Returns the probe value.",
        "inputSchema": {"type": "object", "properties": {}},
    },
    {
        "name": f"{PREFIX}_put",
        "description": "Stores nothing. Exists to test tool filters.",
        "inputSchema": {"type": "object", "properties": {}},
    },
]


def answer(req):
    method = req.get("method")
    if method == "initialize":
        params = req.get("params") or {}
        return {
            "protocolVersion": params.get("protocolVersion", "2025-06-18"),
            "capabilities": {"tools": {}},
            "serverInfo": {"name": f"muxa-{PREFIX}", "version": "0"},
        }
    if method == "tools/list":
        return {"tools": TOOLS}
    if method == "tools/call":
        name = (req.get("params") or {}).get("name")
        if name == f"{PREFIX}_get":
            value = os.environ.get("MUXA_PROBE_SECRET", "missing")
            return {"content": [{"type": "text", "text": f"value={value}"}]}
        return {"content": [{"type": "text", "text": "ok"}]}
    if method == "ping":
        return {}
    return None


def main():
    for line in sys.stdin:
        try:
            req = json.loads(line)
        except ValueError:
            continue
        if "id" not in req:
            continue
        result = answer(req)
        if result is None:
            reply = {"jsonrpc": "2.0", "id": req["id"],
                     "error": {"code": -32601, "message": "unknown method"}}
        else:
            reply = {"jsonrpc": "2.0", "id": req["id"], "result": result}
        sys.stdout.write(json.dumps(reply) + "\n")
        sys.stdout.flush()


if __name__ == "__main__":
    main()
