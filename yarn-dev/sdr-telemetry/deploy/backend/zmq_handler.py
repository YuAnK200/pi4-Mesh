#!/usr/bin/env python3
"""
ZMQ Handler — subscribe to Gateway PUB and push commands back via PUSH.

Two independent coroutines:
  - telemetry_loop: SUB 'telemetry' topic → update Digital Twin
  - cmd_resp_loop:  SUB 'cmd_resp' topic  → forward to WebSocket clients (future)
  - send_command:   PUSH message to Gateway
"""

import asyncio
import json
import logging

import zmq
import zmq.asyncio

logger = logging.getLogger("backend.zmq")


class ZMQHandler:
    """Async ZMQ subscriber + command pusher."""

    def __init__(
        self,
        pub_endpoint: str,
        cmd_endpoint: str,
    ):
        self._pub_endpoint = pub_endpoint
        self._cmd_endpoint = cmd_endpoint
        self._ctx = zmq.asyncio.Context()
        self._sub: zmq.asyncio.Socket | None = None
        self._push: zmq.asyncio.Socket | None = None
        self._running = False
        self._total_telemetry = 0
        self._total_cmd_resp = 0

    async def start(self) -> None:
        """Initialize and connect ZMQ sockets."""
        # SUB socket — subscribe to both telemetry and cmd_resp topics
        self._sub = self._ctx.socket(zmq.SUB)
        self._sub.connect(self._pub_endpoint)
        self._sub.setsockopt_string(zmq.SUBSCRIBE, "telemetry")
        self._sub.setsockopt_string(zmq.SUBSCRIBE, "cmd_resp")
        self._sub.setsockopt(zmq.RCVTIMEO, 2000)
        logger.info("ZMQ SUB connected to %s (topics: telemetry, cmd_resp)", self._pub_endpoint)

        # PUSH socket — send commands to Gateway PULL
        self._push = self._ctx.socket(zmq.PUSH)
        self._push.connect(self._cmd_endpoint)
        self._push.setsockopt(zmq.SNDTIMEO, 5000)
        logger.info("ZMQ PUSH connected to %s", self._cmd_endpoint)

        self._running = True

    async def stop(self) -> None:
        self._running = False
        if self._sub:
            self._sub.close()
        if self._push:
            self._push.close()
        self._ctx.term()
        logger.info("ZMQ handler stopped (telemetry=%d, cmd_resp=%d)",
                     self._total_telemetry, self._total_cmd_resp)

    async def recv_loop(self, on_telemetry=None, on_cmd_resp=None) -> None:
        """Main receive loop — dispatch messages by topic."""
        while self._running:
            try:
                topic = await self._sub.recv_string()
                payload_str = await self._sub.recv_string()
            except zmq.Again:
                # recv timeout — check if still running
                continue
            except zmq.ZMQError as e:
                if not self._running:
                    break
                logger.error("ZMQ recv error: %s", e)
                await asyncio.sleep(1)
                continue

            try:
                msg = json.loads(payload_str)
            except json.JSONDecodeError as e:
                logger.warning("JSON parse error: %s", e)
                continue

            if topic == "telemetry" and on_telemetry:
                source_ip = msg.get("source", "unknown")
                payload = msg.get("payload", {})
                on_telemetry(source_ip, payload)
                self._total_telemetry += 1
            elif topic == "cmd_resp" and on_cmd_resp:
                await on_cmd_resp(msg)
                self._total_cmd_resp += 1

    async def send_command(self, msg: dict) -> None:
        """Send a command message to Gateway via ZMQ PUSH."""
        if not self._push:
            logger.error("PUSH socket not initialized")
            return
        try:
            data = json.dumps(msg)
            await self._push.send_string(data)
            logger.debug("Command sent: %s", data[:200])
        except zmq.ZMQError as e:
            logger.error("Failed to send command: %s", e)

    @property
    def stats(self) -> dict:
        return {
            "telemetry_received": self._total_telemetry,
            "cmd_resp_received": self._total_cmd_resp,
        }
