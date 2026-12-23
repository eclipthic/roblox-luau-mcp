"""Isolated checks for roblox_luau_mcp: compile, hub plumbing, MCP protocol.

Run from the project root:
    python -m unittest discover -s tests -v
No Roblox client is required: the bridge is faked over real loopback HTTP.
"""

from __future__ import annotations

import json
import os
import socket
import subprocess
import sys
import threading
import time
import unittest
import urllib.request
import uuid
from pathlib import Path

PROJECT_ROOT = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(PROJECT_ROOT))


def free_port() -> int:
    with socket.socket(socket.AF_INET, socket.SOCK_STREAM) as sock:
        sock.bind(("127.0.0.1", 0))
        return int(sock.getsockname()[1])


class HubFakeBridgeTest(unittest.TestCase):
    def test_hub_command_roundtrip(self) -> None:
        import server as mcp_server

        port = free_port()
        hub = mcp_server.BridgeHub("unit-test-token", default_timeout=10.0)
        http_server = mcp_server.start_bridge_server(hub, port)
        self.assertIsNotNone(http_server)
        assert http_server is not None
        errors: list[BaseException] = []

        def fake_bridge() -> None:
            try:
                request = urllib.request.Request(
                    f"http://127.0.0.1:{port}/poll?client=fake-1&timeout=10",
                    headers={"X-Bridge-Token": "unit-test-token"},
                    method="GET",
                )
                with urllib.request.urlopen(request, timeout=15) as response:
                    command = json.loads(response.read().decode("utf-8"))
                self.assertEqual(command.get("type"), "command")
                self.assertEqual(command.get("kind"), "status")
                body = json.dumps(
                    {"id": command["id"], "clientId": "fake-1", "ok": True, "result": {"placeId": 4242}, "error": None}
                ).encode("utf-8")
                post = urllib.request.Request(
                    f"http://127.0.0.1:{port}/result",
                    data=body,
                    headers={"X-Bridge-Token": "unit-test-token", "Content-Type": "application/json"},
                    method="POST",
                )
                with urllib.request.urlopen(post, timeout=10) as response:
                    self.assertEqual(response.status, 200)
            except BaseException as exc:  # noqa: BLE001 - surfaced in main thread below
                errors.append(exc)

        thread = threading.Thread(target=fake_bridge, daemon=True)
        thread.start()
        time.sleep(0.3)
        envelope = hub.call("status", {})
        thread.join(timeout=10)
        self.assertEqual(errors, [])
        self.assertTrue(envelope["ok"])
        self.assertEqual(envelope["result"], {"placeId": 4242})
        http_server.shutdown()
        http_server.server_close()

    def test_proxy_forwards_commands_to_owner(self) -> None:
        import server as mcp_server

        port = free_port()
        hub = mcp_server.BridgeHub("unit-test-token", default_timeout=10.0)
        http_server = mcp_server.start_bridge_server(hub, port)
        self.assertIsNotNone(http_server)
        assert http_server is not None
        errors: list[BaseException] = []

        def fake_bridge() -> None:
            try:
                request = urllib.request.Request(
                    f"http://127.0.0.1:{port}/poll?client=proxy-fake-1&timeout=10",
                    headers={"X-Bridge-Token": "unit-test-token"},
                    method="GET",
                )
                with urllib.request.urlopen(request, timeout=15) as response:
                    command = json.loads(response.read().decode("utf-8"))
                body = json.dumps(
                    {"id": command["id"], "clientId": "proxy-fake-1", "ok": True, "result": {"via": "proxy"}, "error": None}
                ).encode("utf-8")
                post = urllib.request.Request(
                    f"http://127.0.0.1:{port}/result",
                    data=body,
                    headers={"X-Bridge-Token": "unit-test-token", "Content-Type": "application/json"},
                    method="POST",
                )
                with urllib.request.urlopen(post, timeout=10) as response:
                    self.assertEqual(response.status, 200)
            except BaseException as exc:  # noqa: BLE001
                errors.append(exc)

        thread = threading.Thread(target=fake_bridge, daemon=True)
        thread.start()
        time.sleep(0.3)
        proxy = mcp_server.RemoteHubProxy("unit-test-token", port, default_timeout=10.0)
        envelope = proxy.call("status", {})
        thread.join(timeout=10)
        self.assertEqual(errors, [])
        self.assertTrue(envelope["ok"])
        self.assertEqual(envelope["result"], {"via": "proxy"})
        self.assertTrue(proxy.clients_snapshot())
        http_server.shutdown()
        http_server.server_close()

    def test_unauthorized_poll_is_rejected(self) -> None:
        import server as mcp_server

        port = free_port()
        hub = mcp_server.BridgeHub("unit-test-token", default_timeout=5.0)
        http_server = mcp_server.start_bridge_server(hub, port)
        self.assertIsNotNone(http_server)
        assert http_server is not None
        try:
            request = urllib.request.Request(
                f"http://127.0.0.1:{port}/poll?client=fake-1&timeout=1",
                headers={"X-Bridge-Token": "wrong-token"},
                method="GET",
            )
            with self.assertRaises(urllib.error.HTTPError) as caught:
                urllib.request.urlopen(request, timeout=5)
            self.assertEqual(caught.exception.code, 401)
        finally:
            http_server.shutdown()
            http_server.server_close()


class McpProtocolClient:
    def __init__(self, proc: subprocess.Popen) -> None:
        self.proc = proc
        self._next_id = 1
        self._pending: dict[Any, dict] = {}
        self._parse_errors: list[dict] = []
        self._condition = threading.Condition()
        self._reader = threading.Thread(target=self._read_loop, daemon=True)
        self._reader.start()

    def _read_loop(self) -> None:
        assert self.proc.stdout is not None
        for raw in self.proc.stdout:
            line = raw.strip()
            if not line:
                continue
            try:
                message = json.loads(line.decode("utf-8"))
            except (ValueError, UnicodeDecodeError):
                continue
            with self._condition:
                if message.get("id") is None and "error" in message:
                    self._parse_errors.append(message)
                else:
                    self._pending[message.get("id")] = message
                self._condition.notify_all()

    def send_raw(self, text: str) -> None:
        assert self.proc.stdin is not None
        self.proc.stdin.write(text.encode("utf-8") + b"\n")
        self.proc.stdin.flush()

    def call(self, method: str, params: dict | None = None, timeout: float = 30.0) -> dict:
        request_id = self._next_id
        self._next_id += 1
        frame: dict[str, Any] = {"jsonrpc": "2.0", "id": request_id, "method": method}
        if params is not None:
            frame["params"] = params
        self.send_raw(json.dumps(frame))
        deadline = time.time() + timeout
        with self._condition:
            while request_id not in self._pending:
                remaining = deadline - time.time()
                if remaining <= 0:
                    raise TimeoutError(f"no response for {method} id={request_id}")
                self._condition.wait(timeout=remaining)
            return self._pending.pop(request_id)

    def notify(self, method: str, params: dict | None = None) -> None:
        frame: dict[str, Any] = {"jsonrpc": "2.0", "method": method}
        if params is not None:
            frame["params"] = params
        self.send_raw(json.dumps(frame))

    def wait_parse_error(self, timeout: float = 10.0) -> dict:
        deadline = time.time() + timeout
        with self._condition:
            while not self._parse_errors:
                remaining = deadline - time.time()
                if remaining <= 0:
                    raise TimeoutError("no parse-error frame received")
                self._condition.wait(timeout=remaining)
            return self._parse_errors.pop(0)


def tool_payload(response: dict) -> tuple[dict, bool]:
    result = response.get("result") or {}
    content = result.get("content") or []
    text = content[0].get("text") if content else ""
    return json.loads(text), bool(result.get("isError"))


class McpSubprocessTest(unittest.TestCase):
    def test_full_protocol_and_fake_bridge(self) -> None:
        port = free_port()
        token = "subprocess-test-token-" + uuid.uuid4().hex[:8]
        env = dict(os.environ)
        env["RBX_BRIDGE_PORT"] = str(port)
        env["RBX_BRIDGE_TOKEN"] = token
        env["RBX_BRIDGE_TIMEOUT_SEC"] = "30"
        env["PYTHONUNBUFFERED"] = "1"
        proc = subprocess.Popen(
            [sys.executable, str(PROJECT_ROOT / "server.py")],
            stdin=subprocess.PIPE,
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
            cwd=str(PROJECT_ROOT),
            env=env,
        )
        client = McpProtocolClient(proc)
        try:
            # Garbage line first: expect parse error, server must stay alive.
            client.send_raw("{not json")
            parse_error = client.wait_parse_error()
            self.assertEqual(parse_error["error"]["code"], -32700)

            init = client.call(
                "initialize",
                {
                    "protocolVersion": "2025-03-26",
                    "capabilities": {},
                    "clientInfo": {"name": "unittest", "version": "0"},
                },
            )
            self.assertEqual(init["result"]["protocolVersion"], "2025-03-26")
            self.assertEqual(init["result"]["serverInfo"]["name"], "roblox-luau-mcp")
            client.notify("notifications/initialized", {})

            pong = client.call("ping")
            self.assertEqual(pong["result"], {})

            tools = client.call("tools/list")["result"]["tools"]
            tool_names = {tool["name"] for tool in tools}
            for expected in (
                "bridge_status",
                "dex_status",
                "dex_get_children",
                "dex_search",
                "dex_get_properties",
                "dex_get_source",
                "dex_run_luau",
                "list_templates",
                "generate_script",
                "validate_luau",
                "lookup_api",
            ):
                self.assertIn(expected, tool_names)

            prompts = client.call("prompts/list")["result"]["prompts"]
            self.assertIn("inspect_place_with_dex_bridge", {prompt["name"] for prompt in prompts})

            # Offline tools work without any bridge.
            payload, is_error = tool_payload(
                client.call("tools/call", {"name": "generate_script", "arguments": {"feature": "esp"}})
            )
            self.assertFalse(is_error)
            self.assertIn("RBX_LUAU_MCP_ESP", payload["script"])

            payload, is_error = tool_payload(
                client.call("tools/call", {"name": "generate_script", "arguments": {"feature": "esp", "options": {"bogus": 1}}})
            )
            self.assertTrue(is_error)
            self.assertIn("bogus", payload["error"])

            payload, is_error = tool_payload(
                client.call("tools/call", {"name": "validate_luau", "arguments": {"code": "local x = 1\nprint(x)"}})
            )
            self.assertFalse(is_error)
            self.assertTrue(payload["ok"])

            payload, is_error = tool_payload(
                client.call("tools/call", {"name": "validate_luau", "arguments": {"code": "wait(1)\nlocal s = \"unterminated"}})
            )
            self.assertFalse(is_error)
            self.assertFalse(payload["ok"])

            payload, is_error = tool_payload(
                client.call(
                    "tools/call",
                    {"name": "lookup_api", "arguments": {"query": "WorldToViewportPoint", "class_name": "Camera"}},
                )
            )
            self.assertFalse(is_error)
            self.assertTrue(any(item.get("name") == "WorldToViewportPoint" for item in payload["matches"]))

            # dex_run_luau is gated off by default in this subprocess env.
            payload, is_error = tool_payload(
                client.call("tools/call", {"name": "dex_run_luau", "arguments": {"code": "return 1"}})
            )
            self.assertTrue(is_error)
            self.assertIn("RBX_MCP_ALLOW_RUN_LUAU", payload["error"])

            # Bridge tools report disconnected cleanly (no crash).
            payload, is_error = tool_payload(
                client.call("tools/call", {"name": "dex_get_root", "arguments": {}})
            )
            self.assertTrue(is_error)
            self.assertFalse(payload["connected"])

            status_payload, status_error = tool_payload(
                client.call("tools/call", {"name": "bridge_status", "arguments": {}})
            )
            self.assertFalse(status_error)
            self.assertFalse(status_payload["bridge"]["connected"])
            self.assertIn(f"127.0.0.1:{port}/bridge.luau", status_payload["loader"]["url"])

            # Unknown tool -> isError payload, protocol stays alive.
            payload, is_error = tool_payload(
                client.call("tools/call", {"name": "does_not_exist", "arguments": {}})
            )
            self.assertTrue(is_error)

            # Fake the in-client bridge over HTTP, then a real dex_status call.
            bridge_errors: list[BaseException] = []
            received: dict[str, Any] = {}

            def fake_bridge_roundtrip() -> None:
                try:
                    request = urllib.request.Request(
                        f"http://127.0.0.1:{port}/poll?client=subtest-1&timeout=25",
                        headers={"X-Bridge-Token": token},
                        method="GET",
                    )
                    with urllib.request.urlopen(request, timeout=30) as response:
                        command = json.loads(response.read().decode("utf-8"))
                    received.update(command)
                    body = json.dumps(
                        {
                            "id": command["id"],
                            "clientId": "subtest-1",
                            "ok": True,
                            "result": {"placeId": 777, "gameName": "FakePlace"},
                            "error": None,
                        }
                    ).encode("utf-8")
                    post = urllib.request.Request(
                        f"http://127.0.0.1:{port}/result",
                        data=body,
                        headers={"X-Bridge-Token": token, "Content-Type": "application/json"},
                        method="POST",
                    )
                    with urllib.request.urlopen(post, timeout=10) as response:
                        self.assertEqual(response.status, 200)
                except BaseException as exc:  # noqa: BLE001
                    bridge_errors.append(exc)

            thread = threading.Thread(target=fake_bridge_roundtrip, daemon=True)
            thread.start()
            time.sleep(0.5)
            payload, is_error = tool_payload(client.call("tools/call", {"name": "dex_status", "arguments": {}}))
            thread.join(timeout=10)
            self.assertEqual(bridge_errors, [])
            self.assertEqual(received.get("kind"), "status")
            self.assertFalse(is_error)
            self.assertEqual(payload["result"]["placeId"], 777)
        finally:
            try:
                if proc.stdin:
                    proc.stdin.close()
            except OSError:
                pass
            try:
                proc.wait(timeout=10)
            except subprocess.TimeoutExpired:
                proc.kill()
                proc.wait(timeout=10)


class LuauBridgeStaticTest(unittest.TestCase):
    def test_bridge_luau_mentions_core_commands(self) -> None:
        source = (PROJECT_ROOT / "bridge.luau").read_text(encoding="utf-8")
        for needle in ("handlers.get_children", "handlers.search", "handlers.get_properties", "handlers.get_source", "/poll", "/result"):
            self.assertIn(needle, source)


if __name__ == "__main__":
    unittest.main()
