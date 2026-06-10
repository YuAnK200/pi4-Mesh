#!/usr/bin/env python3
"""
WebSocket Server — interface between Foxglove Studio and the backend.

Paths:
  /ws/state  — Subscribe to real-time Digital Twin state (JSON push)
  /ws/cmd    — Send commands to drones (Foxglove → ZMQ PUSH → Gateway)
"""

import asyncio
import json
import logging
import uuid
from typing import Callable, Coroutine

import websockets
from websockets.server import WebSocketServerProtocol

logger = logging.getLogger("backend.ws")


class WSServer:
    """WebSocket server managing state subscribers and command receivers."""

    def __init__(
        self,
        host: str = "0.0.0.0",
        port: int = 8765,
        cmd_callback: Callable[[dict], Coroutine] | None = None,
    ):
        self.host = host
        self.port = port
        self._state_clients: set[WebSocketServerProtocol] = set()
        self._cmd_callback = cmd_callback
        self._server = None
        self._pending_cmds: dict[str, WebSocketServerProtocol] = {}  # msg_id → ws client

    async def start(self) -> None:
        """Start the WebSocket server."""
        self._server = await websockets.serve(
            self._handler,
            self.host,
            self.port,
            ping_interval=20,
            ping_timeout=20,
        )
        logger.info("WebSocket server listening on ws://%s:%d", self.host, self.port)

    async def stop(self) -> None:
        if self._server:
            self._server.close()
            await self._server.wait_closed()
            logger.info("WebSocket server stopped")

    async def broadcast_state(self, state: dict) -> None:
        """Send state snapshot to all /ws/state subscribers."""
        if not self._state_clients:
            return
        data = json.dumps(state)
        # Send concurrently, remove disconnected clients
        stale = set()
        async def _send(ws):
            try:
                await ws.send(data)
            except websockets.ConnectionClosed:
                stale.add(ws)
        await asyncio.gather(*[_send(ws) for ws in self._state_clients])
        self._state_clients -= stale

    @property
    def state_client_count(self) -> int:
        return len(self._state_clients)

    # ---- internal ----

    async def _handler(self, ws: WebSocketServerProtocol) -> None:
        """Route WebSocket connections by path."""
        path = ws.request.path if ws.request else "/"
        if path == "/ws/state":
            await self._handle_state(ws)
        elif path == "/ws/cmd":
            await self._handle_cmd(ws)
        else:
            await ws.close(4000, f"Unknown path: {path}")

    async def _handle_state(self, ws: WebSocketServerProtocol) -> None:
        """Handle /ws/state — subscribe to Digital Twin state broadcasts."""
        self._state_clients.add(ws)
        peer = ws.remote_address
        logger.info("State client connected: %s", peer)
        try:
            # Keep alive — client is read-only, just wait for disconnect
            async for _ in ws:
                pass  # ignore any messages from state clients
        finally:
            self._state_clients.discard(ws)
            logger.info("State client disconnected: %s", peer)

    async def _handle_cmd(self, ws: WebSocketServerProtocol) -> None:
        """Handle /ws/cmd — receive commands from Foxglove and forward to Gateway."""
        peer = ws.remote_address
        logger.info("Cmd client connected: %s", peer)
        try:
            async for raw in ws:
                try:
                    cmd = json.loads(raw)
                except json.JSONDecodeError:
                    await ws.send(json.dumps({"error": "invalid JSON"}))
                    continue

                action = cmd.get("action")
                target = cmd.get("target", "")

                if action == "set_role":
                    role = cmd.get("role", "")
                    if not target or not role:
                        await ws.send(json.dumps({"error": "target and role required"}))
                        continue
                    msg_id = str(uuid.uuid4())
                    gateway_msg = {
                        "type": 2,  # CMD_REQUEST
                        "id": msg_id,
                        "target": target,
                        "source": "",
                        "payload": {
                            "action": "set_role",
                            "role": role,
                        },
                    }
                elif action == "cmd":
                    command = cmd.get("command", "")
                    timeout_ms = cmd.get("timeout_ms", 30000)
                    if not target or not command:
                        await ws.send(json.dumps({"error": "target and command required"}))
                        continue
                    msg_id = str(uuid.uuid4())
                    gateway_msg = {
                        "type": 2,  # CMD_REQUEST
                        "id": msg_id,
                        "target": target,
                        "source": "",
                        "payload": {
                            "command": command,
                            "timeout_ms": timeout_ms,
                        },
                    }
                else:
                    await ws.send(json.dumps({"error": f"unknown action: {action}"}))
                    continue

                if self._cmd_callback:
                    await self._cmd_callback(gateway_msg)
                    self._pending_cmds[msg_id] = ws
                    await ws.send(json.dumps({
                        "status": "sent",
                        "id": msg_id,
                        "target": target,
                    }))
                    logger.info("Cmd forwarded: %s → %s (id=%s)", command, target, msg_id)
                else:
                    await ws.send(json.dumps({"error": "cmd routing not configured"}))
        except websockets.ConnectionClosed:
            pass
        finally:
            # Clean up any pending cmds belonging to this client
            stale = [mid for mid, client in self._pending_cmds.items() if client is ws]
            for mid in stale:
                del self._pending_cmds[mid]
            logger.info("Cmd client disconnected: %s", peer)

    async def send_cmd_response(self, msg: dict) -> None:
        """Forward a CMD_RESPONSE from the drone back to the originating WS client."""
        msg_id = msg.get("id", "")
        ws = self._pending_cmds.pop(msg_id, None)
        if ws is None:
            logger.warning("No pending cmd client for id=%s", msg_id)
            return
        payload = msg.get("payload", {})
        response = {
            "status": "completed",
            "id": msg_id,
            "exit_code": payload.get("exit_code"),
            "stdout": payload.get("stdout", ""),
            "stderr": payload.get("stderr", ""),
            "timed_out": payload.get("timed_out", False),
            "duration_ms": payload.get("duration_ms"),
        }
        try:
            await ws.send(json.dumps(response))
            logger.info("Cmd response forwarded to client (id=%s)", msg_id)
        except websockets.ConnectionClosed:
            logger.warning("Cmd client disconnected before response arrived (id=%s)", msg_id)
