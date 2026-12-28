#!/usr/bin/env python3
"""Run the installed Codex stdio service and check its tools and status. No file or album listing."""
import json
from pathlib import Path
import plistlib
import signal
import sys
import subprocess

TOOLS = {"pura_status", "pura_window", "pura_gallery", "pura_files", "pura_receive", "pura_send",
         "pura_create_folder", "pura_move", "pura_delete", "pura_export"}
ACTIVITY_FIELDS = ("connectedAt", "mirrorTrigger", "firstFrameAt", "decodedFrames", "mirrorEngine", "videoBackend", "droppedFrames",
                   "connectionScanFinishedAt", "syncTrigger", "syncStartedAt", "syncFinishedAt")


def rpc(proc, ident, method, params):
    packet = {"jsonrpc": "2.0", "method": method, "params": params}
    if ident:
        packet["id"] = ident
    proc.stdin.write(json.dumps(packet) + "\n")
    proc.stdin.flush()
    if not ident:
        return
    for line in proc.stdout:
        msg = json.loads(line)
        if msg.get("id") == ident:
            if "error" in msg:
                raise RuntimeError("MCP request failed")
            return msg["result"]
    raise RuntimeError("Unexpected EOF")


def check():
    if len(sys.argv) == 2:
        return verify(Path(sys.argv[1]))
    config = json.loads(subprocess.check_output(["codex", "mcp", "get", "screenmoor", "--json"]))
    transport = config["transport"]
    exe = Path.home() / "Applications/ScreenMoor.app/Contents/MacOS/ScreenMoor"
    if (not config["enabled"] or transport["type"] != "stdio" or
            Path(transport["command"]) != exe or transport["args"] != ["--mcp"]):
        raise RuntimeError("Unexpected ScreenMoor registration")
    verify(exe, show_activity=True)


def verify(exe, show_activity=False):
    proc = subprocess.Popen([str(exe), "--mcp"], stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True)
    try:
        result = rpc(proc, 1, "initialize", {"protocolVersion": "2025-06-18", "capabilities": {},
                                           "clientInfo": {"name": "ScreenMoorCheck", "version": "1"}})
        with (exe.parent.parent / "Info.plist").open("rb") as info:
            version = plistlib.load(info)["CFBundleShortVersionString"]
        if result["serverInfo"]["version"] != version:
            raise RuntimeError("ScreenMoor and MCP versions do not match")
        rpc(proc, 0, "notifications/initialized", {})
        tools = rpc(proc, 2, "tools/list", {})["tools"]
        if {tool["name"] for tool in tools} != TOOLS:
            raise RuntimeError("Unexpected tool set")
        for tool in tools:
            if tool["name"] in {"pura_move", "pura_delete"}:
                hints = tool.get("annotations", {})
                if hints.get("destructiveHint") is not True or hints.get("readOnlyHint") is not False:
                    raise RuntimeError("Unsafe file operation annotations")
        status = rpc(proc, 3, "tools/call", {"name": "pura_status", "arguments": {}})
        if status.get("isError"):
            raise RuntimeError("pura_status failed")
        data = json.loads(status["content"][0]["text"])
        print("ScreenMoor", version, result["protocolVersion"], len(tools), "tools", data["usbCount"], "USB",
              data["mirror"], data["photos"])
        if show_activity:
            # Report the current attachment only. A connection or a manual sync
            # alone does not prove automatic video output or an attachment scan.
            events = data.get("activity") or {}
            print(json.dumps({key: events.get(key) for key in ACTIVITY_FIELDS}, ensure_ascii=False))
    finally:
        proc.stdin.close()
        try:
            proc.wait(timeout=8)
        except subprocess.TimeoutExpired:
            proc.kill()
            proc.wait()
            raise
        if proc.returncode:
            raise RuntimeError("MCP server did not exit cleanly")


def expired(*_):
    raise TimeoutError("MCP check timed out")


if __name__ == "__main__":
    signal.signal(signal.SIGALRM, expired)
    signal.alarm(60)
    check()
