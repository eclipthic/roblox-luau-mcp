"""Roblox Luau MCP server: stdio MCP + local HTTP bridge hub for Dex-style inspection.

Transports
----------
* MCP client (OpenCode etc.) <-> this process: stdio, newline-delimited JSON-RPC 2.0.
* This process <-> Luau bridge inside an executor (Xeno etc.): HTTP long-polling
  on 127.0.0.1 (see bridge.luau). The bridge reads the live client DataModel the
  same way Dex Explorer shows it; Dex++ itself has no MCP socket to talk to.

Only the Python standard library is used. Logs go to stderr only; stdout is
reserved for MCP frames.

Environment
-----------
RBX_BRIDGE_PORT            HTTP hub port (default 8393, 0 = ephemeral)
RBX_BRIDGE_TOKEN           Shared bridge token (default: persisted file)
RBX_BRIDGE_TIMEOUT_SEC     Seconds to wait for a bridge answer (default 20)
RBX_MCP_ALLOW_RUN_LUAU     Set to 1/true/yes to enable the dex_run_luau tool
RBX_BRIDGE_DISABLE         Set to 1/true/yes to not start the HTTP hub
RBX_API_DUMP_PATH          Override path for the API dump snapshot (api_reference.py)
"""

from __future__ import annotations

import ctypes
import json
import os
import secrets
import sys
import threading
import time
import uuid
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from queue import Queue, Empty
from typing import Any
from urllib import error as urllib_error
from urllib import request as urllib_request
from urllib.parse import parse_qs, urlparse

SERVER_NAME = "roblox-luau-mcp"
SERVER_VERSION = "0.2.0"
PROTOCOL_VERSIONS = ("2024-11-05", "2025-03-26", "2025-06-18", "2025-11-25")
DEFAULT_PROTOCOL = "2025-03-26"

HERE = Path(__file__).resolve().parent
BRIDGE_LUAU_PATH = HERE / "bridge.luau"
TOKEN_FILE = HERE / "data" / "bridge-token.txt"

ROBLOX_PROCESS_NAMES = {"robloxplayerbeta.exe", "robloxplayerlauncher.exe", "robloxstudiobeta.exe"}


def _env_flag(name: str, default: bool = False) -> bool:
    raw = os.environ.get(name)
    if raw is None:
        return default
    return raw.strip().lower() in {"1", "true", "yes", "on"}


def _env_int(name: str, default: int) -> int:
    raw = os.environ.get(name)
    if raw is None:
        return default
    try:
        return int(raw)
    except ValueError:
        return default


def _log(message: str) -> None:
    print(f"[{SERVER_NAME}] {message}", file=sys.stderr, flush=True)


# ---------------------------------------------------------------------------
# Process detection (informational only; never gates tool calls)
# ---------------------------------------------------------------------------


def list_roblox_processes() -> list[dict[str, Any]]:
    if os.name != "nt":
        return []
    try:
        kernel32 = ctypes.windll.kernel32  # type: ignore[attr-defined]
        kernel32.CreateToolhelp32Snapshot.restype = ctypes.c_void_p
        kernel32.CreateToolhelp32Snapshot.argtypes = [ctypes.c_ulong, ctypes.c_ulong]

        class PROCESSENTRY32W(ctypes.Structure):
            _fields_ = [
                ("dwSize", ctypes.c_ulong),
                ("cntUsage", ctypes.c_ulong),
                ("th32ProcessID", ctypes.c_ulong),
                ("th32DefaultHeapID", ctypes.POINTER(ctypes.c_ulong)),
                ("th32ModuleID", ctypes.c_ulong),
                ("cntThreads", ctypes.c_ulong),
                ("th32ParentProcessID", ctypes.c_ulong),
                ("pcPriClassBase", ctypes.c_long),
                ("dwFlags", ctypes.c_ulong),
                ("szExeFile", ctypes.c_wchar * 260),
            ]

        snapshot = kernel32.CreateToolhelp32Snapshot(0x00000002, 0)
        if not snapshot or snapshot == ctypes.c_void_p(-1).value:
            return []
        try:
            entry = PROCESSENTRY32W()
            entry.dwSize = ctypes.sizeof(entry)
            found: list[dict[str, Any]] = []
            if kernel32.Process32FirstW(snapshot, ctypes.byref(entry)):
                while True:
                    exe = str(entry.szExeFile)
                    if exe.lower() in ROBLOX_PROCESS_NAMES:
                        found.append({"pid": int(entry.th32ProcessID), "exe": exe})
                    if not kernel32.Process32NextW(snapshot, ctypes.byref(entry)):
                        break
            return found
        finally:
            kernel32.CloseHandle(snapshot)
    except Exception:
        return []


# ---------------------------------------------------------------------------
# Bridge hub: HTTP long-poll between MCP tools and the in-client Luau bridge
# ---------------------------------------------------------------------------


class BridgeNotConnected(RuntimeError):
    pass


class BridgeTimeout(RuntimeError):
    pass


class BridgeHub:
    def __init__(self, token: str, default_timeout: float = 20.0) -> None:
        self.token = token
        self.default_timeout = default_timeout
        self._lock = threading.Lock()
        self._clients: dict[str, dict[str, Any]] = {}
        self._queues: dict[str, Queue[dict[str, Any]]] = {}
        self._pending: dict[str, dict[str, Any]] = {}

    # -- client registry -----------------------------------------------------
    def register_client(self, client_id: str, info: dict[str, Any] | None = None) -> None:
        with self._lock:
            entry = self._clients.get(client_id)
            if entry is None:
                entry = {"clientId": client_id, "info": {}, "first_seen": time.time()}
                self._clients[client_id] = entry
                self._queues.setdefault(client_id, Queue())
            entry["last_seen"] = time.time()
            if info:
                entry["info"] = info

    def touch_client(self, client_id: str) -> None:
        with self._lock:
            entry = self._clients.get(client_id)
            if entry is not None:
                entry["last_seen"] = time.time()

    def clients_snapshot(self) -> list[dict[str, Any]]:
        now = time.time()
        with self._lock:
            # Prune bridges that stopped polling (game closed/crashed). An active
            # bridge polls every few seconds and re-registers if ever pruned.
            stale = [
                client_id
                for client_id, entry in self._clients.items()
                if float(entry.get("last_seen", now)) < now - 120.0
            ]
            for client_id in stale:
                del self._clients[client_id]
                self._queues.pop(client_id, None)
            snapshot = []
            for entry in self._clients.values():
                snapshot.append(
                    {
                        "clientId": entry["clientId"],
                        "info": entry.get("info") or {},
                        "connectedAgoSec": round(now - float(entry.get("last_seen", now)), 1),
                    }
                )
            return snapshot

    def pick_client(self, client_id: str | None) -> str | None:
        with self._lock:
            if client_id:
                return client_id if client_id in self._clients else None
            if not self._clients:
                return None
            freshest = max(self._clients.values(), key=lambda item: float(item.get("last_seen", 0)))
            return str(freshest["clientId"])

    # -- command channel -----------------------------------------------------
    def enqueue(self, client_id: str, command: dict[str, Any]) -> None:
        with self._lock:
            queue = self._queues.setdefault(client_id, Queue())
        queue.put(command)

    def poll(self, client_id: str, timeout: float) -> dict[str, Any] | None:
        self.register_client(client_id)
        with self._lock:
            queue = self._queues[client_id]
        try:
            command = queue.get(timeout=max(0.0, min(timeout, 25.0)))
        except Empty:
            return None
        self.touch_client(client_id)
        return command

    def respond(self, command_id: str, ok: bool, result: Any, error: Any) -> bool:
        with self._lock:
            pending = self._pending.get(command_id)
        if pending is None:
            return False
        pending["ok"] = ok
        pending["result"] = result
        pending["error"] = error
        pending["event"].set()
        return True

    def call(
        self,
        kind: str,
        args: dict[str, Any] | None = None,
        *,
        client_id: str | None = None,
        timeout: float | None = None,
    ) -> dict[str, Any]:
        target = self.pick_client(client_id)
        if target is None:
            raise BridgeNotConnected(
                "No Luau bridge is connected. Start the MCP server, then in your executor run: "
                'loadstring(game:HttpGet("http://127.0.0.1:<port>/bridge.luau"))() '
                "(see bridge_status for the exact URL/port on this machine)."
            )
        command_id = uuid.uuid4().hex
        pending: dict[str, Any] = {"event": threading.Event(), "ok": False, "result": None, "error": None}
        with self._lock:
            self._pending[command_id] = pending
        try:
            self.enqueue(target, {"type": "command", "id": command_id, "kind": kind, "args": args or {}})
            wait_s = self.default_timeout if timeout is None else timeout
            if not pending["event"].wait(timeout=wait_s):
                raise BridgeTimeout(
                    f"Bridge client {target} did not answer '{kind}' within {wait_s:.0f}s "
                    "(is the game focused/unpaused and the bridge script still running?)"
                )
        finally:
            with self._lock:
                self._pending.pop(command_id, None)
        return {
            "clientId": target,
            "kind": kind,
            "ok": bool(pending["ok"]),
            "result": pending["result"],
            "error": pending["error"],
        }


class RemoteHubProxy:
    """Stand-in hub used when another server.py instance already owns the port.

    OpenCode may spawn several server.py processes (one per session); without
    this, each would keep its own bridge clients and tools would randomly see
    an empty hub. The elected owner serves the bridge endpoints; additional
    instances forward commands to it over the same loopback port.
    """

    def __init__(self, token: str, port: int, default_timeout: float = 20.0) -> None:
        self.token = token
        self.port = port
        self.default_timeout = default_timeout
        self.base_url = f"http://127.0.0.1:{port}"

    def _request(self, method: str, path: str, body: dict[str, Any] | None = None, timeout: float = 15.0) -> dict[str, Any]:
        data = json.dumps(body).encode("utf-8") if body is not None else None
        request = urllib_request.Request(
            self.base_url + path,
            data=data,
            method=method,
            headers={"X-Bridge-Token": self.token, "Content-Type": "application/json"},
        )
        with urllib_request.urlopen(request, timeout=timeout) as response:
            parsed = json.loads(response.read().decode("utf-8"))
        return parsed if isinstance(parsed, dict) else {}

    def clients_snapshot(self) -> list[dict[str, Any]]:
        try:
            state = self._request("GET", "/clients-state", timeout=5.0)
        except Exception:
            return []
        clients = state.get("clients")
        return clients if isinstance(clients, list) else []

    def call(
        self,
        kind: str,
        args: dict[str, Any] | None = None,
        *,
        client_id: str | None = None,
        timeout: float | None = None,
    ) -> dict[str, Any]:
        wait_s = self.default_timeout if timeout is None else timeout
        payload = {"kind": kind, "args": args or {}, "clientId": client_id, "timeout": wait_s}
        try:
            return self._request("POST", "/command", payload, timeout=wait_s + 15.0)
        except urllib_error.HTTPError as exc:
            detail: dict[str, Any] = {}
            try:
                detail = json.loads(exc.read().decode("utf-8") or "{}")
            except (ValueError, UnicodeDecodeError):
                detail = {}
            message = str(detail.get("error") or f"bridge hub owner returned HTTP {exc.code}")
            if detail.get("errorType") == "timeout" or exc.code == 504:
                raise BridgeTimeout(message) from exc
            raise BridgeNotConnected(message) from exc
        except (urllib_error.URLError, TimeoutError, OSError) as exc:
            raise BridgeNotConnected(
                f"Bridge hub owner is unreachable at {self.base_url} ({exc}); "
                "restart OpenCode so a fresh owner can bind the port."
            ) from exc


def load_or_create_token() -> str:
    env_token = os.environ.get("RBX_BRIDGE_TOKEN", "").strip()
    if env_token:
        return env_token
    try:
        if TOKEN_FILE.is_file():
            existing = TOKEN_FILE.read_text(encoding="utf-8").strip()
            if existing:
                return existing
        TOKEN_FILE.parent.mkdir(parents=True, exist_ok=True)
        created = secrets.token_urlsafe(32)
        TOKEN_FILE.write_text(created + "\n", encoding="utf-8")
        return created
    except OSError:
        return secrets.token_urlsafe(32)


def make_http_handler(hub: BridgeHub, bridge_source: str, port: int):
    class Handler(BaseHTTPRequestHandler):
        server_version = "RBXBridge/1"

        def log_message(self, fmt: str, *args: Any) -> None:  # keep stderr clean-ish
            _log(f"http {self.command} {self.path} -> {fmt % args}")

        def _send_json(self, status: int, payload: dict[str, Any]) -> None:
            body = json.dumps(payload, ensure_ascii=False).encode("utf-8")
            self.send_response(status)
            self.send_header("Content-Type", "application/json; charset=utf-8")
            self.send_header("Content-Length", str(len(body)))
            self.end_headers()
            self.wfile.write(body)

        def _authorized(self, query: dict[str, list[str]]) -> bool:
            header_token = self.headers.get("X-Bridge-Token", "")
            query_token = (query.get("token") or [""])[0]
            return bool(hub.token) and (header_token == hub.token or query_token == hub.token)

        def _read_json_body(self) -> dict[str, Any]:
            length = int(self.headers.get("Content-Length") or 0)
            if length <= 0:
                return {}
            raw = self.rfile.read(length)
            try:
                parsed = json.loads(raw.decode("utf-8"))
            except (ValueError, UnicodeDecodeError):
                return {}
            return parsed if isinstance(parsed, dict) else {}

        def do_GET(self) -> None:
            parsed = urlparse(self.path)
            query = parse_qs(parsed.query)
            if parsed.path == "/health":
                self._send_json(200, {"ok": True, "clients": len(hub.clients_snapshot()), "port": port})
                return
            if parsed.path == "/bridge.luau":
                try:
                    source_now = BRIDGE_LUAU_PATH.read_text(encoding="utf-8")
                except OSError:
                    source_now = bridge_source
                body = (
                    source_now.replace("__BRIDGE_PORT__", str(port))
                    .replace("__BRIDGE_TOKEN__", hub.token)
                    .encode("utf-8")
                )
                self.send_response(200)
                self.send_header("Content-Type", "text/plain; charset=utf-8")
                self.send_header("Content-Length", str(len(body)))
                self.end_headers()
                self.wfile.write(body)
                return
            if parsed.path == "/poll":
                if not self._authorized(query):
                    self._send_json(401, {"error": "unauthorized: stale or missing bridge token; re-run the loader line in your executor"})
                    return
                client_id = (query.get("client") or [""])[0]
                if not client_id:
                    self._send_json(400, {"error": "missing client parameter"})
                    return
                try:
                    timeout_s = float((query.get("timeout") or ["20"])[0])
                except ValueError:
                    timeout_s = 20.0
                command = hub.poll(client_id, timeout_s)
                if command is None:
                    self._send_json(200, {"type": "noop"})
                else:
                    self._send_json(200, command)
                return
            if parsed.path == "/clients-state":
                if not self._authorized(query):
                    self._send_json(401, {"error": "unauthorized"})
                    return
                self._send_json(200, {"clients": hub.clients_snapshot()})
                return
            self._send_json(404, {"error": "not found"})

        def do_POST(self) -> None:
            parsed = urlparse(self.path)
            query = parse_qs(parsed.query)
            if parsed.path not in ("/hello", "/result", "/command"):
                self._send_json(404, {"error": "not found"})
                return
            if not self._authorized(query):
                self._send_json(401, {"error": "unauthorized: stale or missing bridge token; re-run the loader line in your executor"})
                return
            payload = self._read_json_body()
            if parsed.path == "/command":
                kind = str(payload.get("kind") or "")
                command_args = payload.get("args") if isinstance(payload.get("args"), dict) else {}
                raw_client = payload.get("clientId")
                command_client_id = raw_client if isinstance(raw_client, str) and raw_client else None
                try:
                    timeout_value = float(payload.get("timeout") or 20.0)
                except (TypeError, ValueError):
                    timeout_value = 20.0
                timeout_value = max(1.0, min(timeout_value, 120.0))
                try:
                    envelope = hub.call(kind, command_args, client_id=command_client_id, timeout=timeout_value)
                except BridgeNotConnected as exc:
                    self._send_json(503, {"errorType": "not_connected", "error": str(exc)})
                    return
                except BridgeTimeout as exc:
                    self._send_json(504, {"errorType": "timeout", "error": str(exc)})
                    return
                except Exception as exc:  # noqa: BLE001 - report to the proxying instance
                    self._send_json(500, {"errorType": "error", "error": str(exc)})
                    return
                self._send_json(200, envelope)
                return
            if parsed.path == "/hello":
                client_id = str(payload.get("clientId") or "")
                info = payload.get("info") if isinstance(payload.get("info"), dict) else {}
                if client_id:
                    hub.register_client(client_id, info)
                self._send_json(200, {"ok": True})
                return
            command_id = str(payload.get("id") or "")
            client_id = str(payload.get("clientId") or "")
            if client_id:
                hub.touch_client(client_id)
            accepted = hub.respond(command_id, bool(payload.get("ok")), payload.get("result"), payload.get("error"))
            self._send_json(200, {"ok": accepted})

    return Handler


class _HubHTTPServer(ThreadingHTTPServer):
    # One owner only: with SO_REUSEADDR a second instance could also bind the
    # port on Windows and bridge polls would land on random hubs.
    allow_reuse_address = False
    daemon_threads = True


def start_bridge_server(hub: BridgeHub, port: int) -> ThreadingHTTPServer | None:
    if _env_flag("RBX_BRIDGE_DISABLE"):
        _log("HTTP bridge hub disabled via RBX_BRIDGE_DISABLE")
        return None
    try:
        bridge_source = BRIDGE_LUAU_PATH.read_text(encoding="utf-8")
    except OSError as exc:
        _log(f"warning: cannot read bridge.luau ({exc}); /bridge.luau will serve a stub")
        bridge_source = "-- bridge.luau missing on the MCP server machine\n"
    try:
        server = _HubHTTPServer(("127.0.0.1", port), make_http_handler(hub, bridge_source, port))
    except OSError as exc:
        _log(f"warning: HTTP bridge hub failed to bind 127.0.0.1:{port} ({exc}); Dex tools will be unavailable")
        return None
    thread = threading.Thread(target=server.serve_forever, name="rbx-bridge-http", daemon=True)
    thread.start()
    bound_port = int(server.server_address[1])
    _log(f"bridge hub on http://127.0.0.1:{bound_port} (loader: http://127.0.0.1:{bound_port}/bridge.luau)")
    return server


# ---------------------------------------------------------------------------
# MCP tool definitions
# ---------------------------------------------------------------------------

CLIENT_ID_PROP = {
    "type": "string",
    "description": "Optional bridge client id (from bridge_status). Omit to use the most recently active bridge.",
}

TOOLS: list[dict[str, Any]] = [
    {
        "name": "bridge_status",
        "description": "Report whether Roblox processes exist and whether the in-executor Luau bridge is connected, plus the exact loader line to run in Xeno. Start here when Dex inspection tools fail. Never returns the bridge token.",
        "inputSchema": {"type": "object", "properties": {}, "additionalProperties": False},
    },
    {
        "name": "dex_status",
        "description": "Ask the connected bridge for live client info: place id/name, job id, local player, executor name and capabilities (request/loadstring/decompile/WebSocket).",
        "inputSchema": {"type": "object", "properties": {"clientId": CLIENT_ID_PROP}, "additionalProperties": False},
    },
    {
        "name": "dex_get_root",
        "description": "List top-level services (direct children of game) as seen by the live client DataModel.",
        "inputSchema": {"type": "object", "properties": {"clientId": CLIENT_ID_PROP}, "additionalProperties": False},
    },
    {
        "name": "dex_get_children",
        "description": "List direct children of an instance by dotted path (e.g. game.Workspace, game.Players.LocalPlayer.Character). Optional classFilter and limit (default 200, max 1000), truncated flag included.",
        "inputSchema": {
            "type": "object",
            "properties": {
                "path": {"type": "string", "description": "Dotted instance path starting with game (default 'game')."},
                "classFilter": {"type": "string", "description": "Optional exact ClassName filter, e.g. MeshPart."},
                "limit": {"type": "integer", "description": "Max children returned (default 200, max 1000)."},
                "clientId": CLIENT_ID_PROP,
            },
            "additionalProperties": False,
        },
    },
    {
        "name": "dex_get_by_path",
        "description": "Resolve a dotted path to a node summary (name, className, path, pathSegments). Use after dex_search to confirm an exact target.",
        "inputSchema": {
            "type": "object",
            "properties": {
                "path": {"type": "string", "description": "Dotted instance path starting with game."},
                "clientId": CLIENT_ID_PROP,
            },
            "required": ["path"],
            "additionalProperties": False,
        },
    },
    {
        "name": "dex_get_properties",
        "description": "Read properties of an instance by path. Without 'properties' the bridge returns every readable property from a broad candidate list plus attributes (Luau cannot enumerate all properties). Pass an explicit string array for exact fields; unreadable ones are reported in propertyErrors.",
        "inputSchema": {
            "type": "object",
            "properties": {
                "path": {"type": "string", "description": "Dotted instance path starting with game."},
                "properties": {"type": "array", "items": {"type": "string"}, "description": "Optional exact property names to read."},
                "clientId": CLIENT_ID_PROP,
            },
            "required": ["path"],
            "additionalProperties": False,
        },
    },
    {
        "name": "dex_search",
        "description": "Recursively search the live DataModel by name substring (case-insensitive) with optional ClassName filter, rootPath, limit (default 100, max 500) and maxDepth. Returns paths, visited count and truncated flag; visits are capped at 50000 instances.",
        "inputSchema": {
            "type": "object",
            "properties": {
                "query": {"type": "string", "description": "Name substring to search for (empty matches everything up to limit)."},
                "rootPath": {"type": "string", "description": "Dotted root path (default 'game')."},
                "classFilter": {"type": "string", "description": "Optional exact ClassName filter."},
                "limit": {"type": "integer", "description": "Max matches returned (default 100, max 500)."},
                "maxDepth": {"type": "integer", "description": "Max depth below rootPath (default 16, max 64)."},
                "clientId": CLIENT_ID_PROP,
            },
            "required": ["query"],
            "additionalProperties": False,
        },
    },
    {
        "name": "dex_get_source",
        "description": "Read Source of a Script/LocalScript/ModuleScript by path if readable on the client (falls back to executor decompile() when available). Server-only scripts are not replicated and will report readable=false with a reason.",
        "inputSchema": {
            "type": "object",
            "properties": {
                "path": {"type": "string", "description": "Dotted path to the script instance."},
                "maxChars": {"type": "integer", "description": "Max source characters returned (default 100000)."},
                "clientId": CLIENT_ID_PROP,
            },
            "required": ["path"],
            "additionalProperties": False,
        },
    },
    {
        "name": "dex_run_luau",
        "description": "Execute arbitrary Luau in the connected client and return encoded return values. Power tool, disabled unless the server env RBX_MCP_ALLOW_RUN_LUAU is set. Infinite loops cannot be preempted from the bridge.",
        "inputSchema": {
            "type": "object",
            "properties": {
                "code": {"type": "string", "description": "Luau chunk to run via loadstring."},
                "clientId": CLIENT_ID_PROP,
            },
            "required": ["code"],
            "additionalProperties": False,
        },
    },
    {
        "name": "list_templates",
        "description": "List Luau cheat-helper templates (esp, aimbot, walkspeed, jump, noclip, fly, teleport, fullbright, infinite_jump) with parameter specs, defaults and notes. Optionally filter by one feature name.",
        "inputSchema": {
            "type": "object",
            "properties": {"feature": {"type": "string", "description": "Optional single feature name."}},
            "additionalProperties": False,
        },
    },
    {
        "name": "generate_script",
        "description": "Generate a complete client-side Luau script for one feature with validated options (omitted options use defaults). Run validate_luau on the result before executing it anywhere.",
        "inputSchema": {
            "type": "object",
            "properties": {
                "feature": {"type": "string", "description": "Feature name, e.g. esp."},
                "options": {"type": "object", "description": "Option overrides matching list_templates parameter names."},
            },
            "required": ["feature"],
            "additionalProperties": False,
        },
    },
    {
        "name": "validate_luau",
        "description": "Lightweight lexical lint for Luau: unterminated strings/comments, bracket balance, heuristic block balance, deprecated globals (wait/spawn/delay), method-name casing, Instance.new parenting, and GetService/Instance.new names checked against the cached API snapshot. Not a full parser or typechecker.",
        "inputSchema": {
            "type": "object",
            "properties": {"code": {"type": "string", "description": "Luau source to check."}},
            "required": ["code"],
            "additionalProperties": False,
        },
    },
    {
        "name": "lookup_api",
        "description": "Search the cached Roblox API-dump snapshot (978 classes) by class/member/enum/executor-global name, or browse one class with class_name. Signatures omit return types (not present in the dump).",
        "inputSchema": {
            "type": "object",
            "properties": {
                "query": {"type": "string", "description": "Class, member, enum or executor-global name/substring."},
                "class_name": {"type": "string", "description": "Optional class/enum to scope the search to."},
                "limit": {"type": "integer", "description": "Max matches (default 20, max 50)."},
            },
            "additionalProperties": False,
        },
    },
]

PROMPTS: list[dict[str, Any]] = [
    {
        "name": "build_luau_cheat",
        "description": "Build a Roblox Luau cheat helper script with the template catalog, then validate it.",
        "arguments": [
            {"name": "feature", "description": "Template feature (esp, aimbot, walkspeed, jump, noclip, fly, teleport, fullbright, infinite_jump).", "required": True},
            {"name": "details", "description": "Free-form requirements to map onto template options.", "required": False},
        ],
    },
    {
        "name": "inspect_place_with_dex_bridge",
        "description": "Inspect the live place structure through the Dex bridge tools, starting from bridge_status.",
        "arguments": [
            {"name": "goal", "description": "What to find in the place (e.g. remotes, a GUI, a shop handler).", "required": False},
        ],
    },
    {
        "name": "review_luau_script",
        "description": "Review a Luau script: validate it, then explain correctness and Roblox API usage against the snapshot.",
        "arguments": [
            {"name": "code", "description": "Luau source to review.", "required": True},
        ],
    },
]


# ---------------------------------------------------------------------------
# Tool dispatch
# ---------------------------------------------------------------------------


class ToolContext:
    def __init__(self, hub: Any, port: int) -> None:
        self.hub = hub
        self.port = port
        self.allow_run_luau = _env_flag("RBX_MCP_ALLOW_RUN_LUAU")

    def loader_line(self) -> str:
        return f'loadstring(game:HttpGet("http://127.0.0.1:{self.port}/bridge.luau"))()'

    def bridge_call(self, kind: str, args: dict[str, Any] | None, client_id: str | None) -> tuple[dict[str, Any], bool]:
        if self.hub is None:
            raise BridgeNotConnected("HTTP bridge hub is disabled on this server process (RBX_BRIDGE_DISABLE).")
        envelope = self.hub.call(kind, args or {}, client_id=client_id)
        if not envelope["ok"]:
            return (
                {
                    "connected": True,
                    "clientId": envelope["clientId"],
                    "kind": kind,
                    "error": envelope["error"],
                    "hint": "The bridge is connected but the command failed inside the client; check the error text and the path/class names.",
                },
                True,
            )
        result = envelope["result"]
        if isinstance(result, dict):
            result = {**result, "clientId": envelope["clientId"]}
        return {"connected": True, "kind": kind, "result": result}, False


def _opt_client_id(args: dict[str, Any]) -> str | None:
    value = args.get("clientId")
    if value is None:
        return None
    if not isinstance(value, str) or not value.strip():
        raise ValueError("clientId must be a non-empty string when provided")
    return value.strip()


def _req_str(args: dict[str, Any], name: str) -> str:
    value = args.get(name)
    if not isinstance(value, str) or not value.strip():
        raise ValueError(f"'{name}' is required and must be a non-empty string")
    return value


def _opt_int(args: dict[str, Any], name: str, default: int, minimum: int, maximum: int) -> int:
    value = args.get(name, default)
    if isinstance(value, bool) or not isinstance(value, (int, float)):
        raise ValueError(f"'{name}' must be an integer")
    return max(minimum, min(maximum, int(float(value))))


def call_tool(ctx: ToolContext, name: str, raw_args: Any) -> tuple[Any, bool]:
    """Returns (payload, is_error)."""
    if raw_args is None:
        args: dict[str, Any] = {}
    elif isinstance(raw_args, dict):
        args = raw_args
    else:
        raise ValueError("tool arguments must be a JSON object")

    if name == "bridge_status":
        processes = list_roblox_processes()
        clients = ctx.hub.clients_snapshot() if ctx.hub is not None else []
        return {
            "roblox_processes": processes,
            "roblox_process_found": bool(processes),
            "bridge": {
                "hub_enabled": ctx.hub is not None,
                "port": ctx.port if ctx.hub is not None else None,
                "connected": bool(clients),
                "clients": clients,
                "allow_run_luau": ctx.allow_run_luau,
            },
            "loader": {
                "url": f"http://127.0.0.1:{ctx.port}/bridge.luau",
                "luau_line": ctx.loader_line(),
                "instructions": (
                    "In your executor (Xeno tab), run the loader line once per Roblox client after joining a place. "
                    "The server injects the current bridge token into the served script; if you see 401 the bridge is stale - re-run the loader. "
                    "Dex++ (AZYsGithub) has no built-in MCP socket: these tools read the same live DataModel Dex++ displays, they do not read Dex++ UI selection."
                ),
            },
            "limits": [
                "Only the client-replicated DataModel is visible (no ServerStorage/ServerScriptService, no server values).",
                "Live transport is HTTP long-polling on loopback; commands time out after RBX_BRIDGE_TIMEOUT_SEC (default 20s).",
            ],
        }, False

    if name == "dex_status":
        return ctx.bridge_call("status", {}, _opt_client_id(args))
    if name == "dex_get_root":
        return ctx.bridge_call("get_root", {}, _opt_client_id(args))
    if name == "dex_get_children":
        bridge_args: dict[str, Any] = {"path": args.get("path") or "game", "limit": _opt_int(args, "limit", 200, 1, 1000)}
        if isinstance(args.get("classFilter"), str):
            bridge_args["classFilter"] = args["classFilter"]
        return ctx.bridge_call("get_children", bridge_args, _opt_client_id(args))
    if name == "dex_get_by_path":
        return ctx.bridge_call("get_by_path", {"path": _req_str(args, "path")}, _opt_client_id(args))
    if name == "dex_get_properties":
        bridge_args = {"path": _req_str(args, "path")}
        props = args.get("properties")
        if props is not None:
            if not isinstance(props, list) or not all(isinstance(item, str) for item in props):
                raise ValueError("'properties' must be an array of strings")
            bridge_args["properties"] = props
        return ctx.bridge_call("get_properties", bridge_args, _opt_client_id(args))
    if name == "dex_search":
        bridge_args = {
            "query": _req_str(args, "query"),
            "limit": _opt_int(args, "limit", 100, 1, 500),
            "maxDepth": _opt_int(args, "maxDepth", 16, 0, 64),
        }
        if isinstance(args.get("rootPath"), str):
            bridge_args["rootPath"] = args["rootPath"]
        if isinstance(args.get("classFilter"), str):
            bridge_args["classFilter"] = args["classFilter"]
        return ctx.bridge_call("search", bridge_args, _opt_client_id(args))
    if name == "dex_get_source":
        bridge_args = {"path": _req_str(args, "path"), "maxChars": _opt_int(args, "maxChars", 100000, 1000, 500000)}
        return ctx.bridge_call("get_source", bridge_args, _opt_client_id(args))
    if name == "dex_run_luau":
        if not ctx.allow_run_luau:
            return {
                "error": "dex_run_luau is disabled on this server process. Set env RBX_MCP_ALLOW_RUN_LUAU=true (and restart the MCP server) to enable arbitrary Luau execution in the client.",
                "connected": bool(ctx.hub and ctx.hub.clients_snapshot()),
            }, True
        return ctx.bridge_call("run_luau", {"code": _req_str(args, "code")}, _opt_client_id(args))

    if name == "list_templates":
        from templates import template_catalog

        feature = args.get("feature")
        if feature is not None and not isinstance(feature, str):
            raise ValueError("'feature' must be a string")
        return template_catalog(feature), False
    if name == "generate_script":
        from templates import generate_script

        options = args.get("options")
        if options is not None and not isinstance(options, dict):
            raise ValueError("'options' must be a JSON object")
        return generate_script(_req_str(args, "feature"), options), False
    if name == "validate_luau":
        from luau_validate import validate_luau

        code = args.get("code")
        if not isinstance(code, str):
            raise ValueError("'code' is required and must be a string")
        sets: dict[str, Any] = {}
        try:
            from api_reference import get_validation_sets

            sets = get_validation_sets()
        except Exception:
            sets = {}
        return validate_luau(code, **sets), False
    if name == "lookup_api":
        from api_reference import lookup_api

        query = args.get("query") or ""
        class_name = args.get("class_name") or ""
        if not isinstance(query, str) or not isinstance(class_name, str):
            raise ValueError("'query' and 'class_name' must be strings")
        return lookup_api(query, class_name, _opt_int(args, "limit", 20, 1, 50)), False

    return {"error": f"Unknown tool '{name}'", "tools": [tool["name"] for tool in TOOLS]}, True


def get_prompt(name: str, raw_args: Any) -> dict[str, Any] | None:
    args = raw_args if isinstance(raw_args, dict) else {}
    if name == "build_luau_cheat":
        feature = str(args.get("feature") or "esp")
        details = str(args.get("details") or "")
        text = (
            f"Build a Roblox Luau helper for feature '{feature}'. "
            "First call list_templates with that feature to see exact options and notes, "
            "then generate_script with sensible options (map the details below onto real option names), "
            f"then validate_luau on the generated script and fix any errors. Details: {details or '(none given)'} "
            "Remind me the script is client-side and needs an executor; server validation can override client changes."
        )
    elif name == "inspect_place_with_dex_bridge":
        goal = str(args.get("goal") or "")
        text = (
            "Inspect the live place structure through the Dex bridge. "
            "1) Call bridge_status and confirm a bridge client is connected (if not, have me run the loader line in Xeno). "
            "2) Call dex_status, then dex_get_root. "
            "3) Walk down with dex_get_children / dex_search (Remotes, GUI, handlers - pick what fits the goal) and read exact values with dex_get_properties. "
            "4) Use dex_get_source only for scripts that are readable on the client. "
            f"Goal: {goal or '(explore and summarize the structure)'} "
            "Report paths exactly as returned; distinguish client-visible facts from inferences. Server-only objects are not visible."
        )
    elif name == "review_luau_script":
        code = str(args.get("code") or "")
        text = (
            "Review this Luau script for Roblox correctness. "
            "First call validate_luau with the exact code, then check API names with lookup_api where the lint is unsure. "
            "Separate proven issues (lint errors, wrong names) from runtime risks (ordering, respawn handling, server overrides). "
            f"Script:\n{code}"
        )
    else:
        return None
    return {"description": name, "messages": [{"role": "user", "content": {"type": "text", "text": text}}]}


# ---------------------------------------------------------------------------
# MCP stdio plumbing
# ---------------------------------------------------------------------------


def _write_frame(payload: dict[str, Any]) -> None:
    line = json.dumps(payload, ensure_ascii=False, separators=(",", ":"))
    try:
        sys.stdout.buffer.write(line.encode("utf-8") + b"\n")
        sys.stdout.buffer.flush()
    except (BrokenPipeError, OSError):
        pass


def _result(request_id: Any, result: Any) -> dict[str, Any]:
    return {"jsonrpc": "2.0", "id": request_id, "result": result}


def _error(request_id: Any, code: int, message: str) -> dict[str, Any]:
    return {"jsonrpc": "2.0", "id": request_id, "error": {"code": code, "message": message}}


def handle_message(ctx: ToolContext, message: dict[str, Any]) -> dict[str, Any] | None:
    method = message.get("method")
    request_id = message.get("id")
    params = message.get("params") if isinstance(message.get("params"), dict) else {}
    is_notification = "id" not in message

    if method == "initialize":
        requested = params.get("protocolVersion")
        negotiated = requested if requested in PROTOCOL_VERSIONS else DEFAULT_PROTOCOL
        return _result(
            request_id,
            {
                "protocolVersion": negotiated,
                "capabilities": {"tools": {"listChanged": False}, "prompts": {"listChanged": False}},
                "serverInfo": {"name": SERVER_NAME, "version": SERVER_VERSION},
                "instructions": (
                    "Dex-style live inspection needs the Luau bridge running in an executor inside Roblox: "
                    "call bridge_status first and use its loader line. Template/validation/API tools work offline."
                ),
            },
        )
    if isinstance(method, str) and method.startswith("notifications/"):
        return None
    if method == "ping":
        return _result(request_id, {})
    if method == "tools/list":
        return _result(request_id, {"tools": TOOLS})
    if method == "tools/call":
        tool_name = params.get("name")
        try:
            payload, is_error = call_tool(ctx, str(tool_name), params.get("arguments"))
        except BridgeNotConnected as exc:
            payload, is_error = {"error": str(exc), "connected": False}, True
        except BridgeTimeout as exc:
            payload, is_error = {"error": str(exc), "connected": True}, True
        except Exception as exc:  # validation errors and helper errors surface as tool errors, not protocol crashes
            payload, is_error = {"error": str(exc)}, True
        return _result(
            request_id,
            {
                "content": [{"type": "text", "text": json.dumps(payload, ensure_ascii=False, indent=2)}],
                "isError": is_error,
            },
        )
    if method == "prompts/list":
        return _result(request_id, {"prompts": PROMPTS})
    if method == "prompts/get":
        prompt = get_prompt(str(params.get("name")), params.get("arguments"))
        if prompt is None:
            return _error(request_id, -32602, f"Unknown prompt '{params.get('name')}'")
        return _result(request_id, prompt)
    if is_notification:
        return None
    return _error(request_id, -32601, f"Method not found: {method}")


def serve_stdio(ctx: ToolContext) -> int:
    _log("MCP stdio ready")
    for raw_line in sys.stdin.buffer:
        line = raw_line.strip()
        if not line:
            continue
        try:
            message = json.loads(line.decode("utf-8"))
        except (ValueError, UnicodeDecodeError):
            _write_frame(_error(None, -32700, "Parse error: invalid JSON line"))
            continue
        if not isinstance(message, dict):
            _write_frame(_error(None, -32600, "Invalid Request: expected a JSON object"))
            continue
        try:
            response = handle_message(ctx, message)
        except Exception as exc:  # last-resort guard: one bad frame must not kill the server
            _log(f"handler error: {exc!r}")
            response = _error(message.get("id"), -32603, f"Internal error: {exc}")
        if response is not None:
            _write_frame(response)
    return 0


def main() -> int:
    port = _env_int("RBX_BRIDGE_PORT", 8393)
    timeout_s = float(_env_int("RBX_BRIDGE_TIMEOUT_SEC", 20))
    hub: Any = None
    bound_port = port
    if not _env_flag("RBX_BRIDGE_DISABLE"):
        token = load_or_create_token()
        candidate_hub = BridgeHub(token, default_timeout=timeout_s)
        http_server = start_bridge_server(candidate_hub, port)
        if http_server is not None:
            hub = candidate_hub
            bound_port = int(http_server.server_address[1])
        else:
            hub = RemoteHubProxy(token, port, default_timeout=timeout_s)
            bound_port = port
            _log("bridge hub is owned by another server.py instance; proxying bridge commands to it")
    ctx = ToolContext(hub, bound_port)
    try:
        return serve_stdio(ctx)
    except KeyboardInterrupt:
        return 130


if __name__ == "__main__":
    raise SystemExit(main())
