#!/usr/bin/env python3
"""
SDR Telemetry Backend — Digital Twin + WebSocket Server.

Entry point that wires together:
  - ZMQ SUB (telemetry + cmd_resp) → Digital Twin state update
  - WebSocket Server → Foxglove Studio interface
  - ZMQ PUSH → Gateway command routing
  - Periodic state broadcast to all WS clients

Environment variables:
  GATEWAY_MESH_IP             — Central SDR gateway mesh IP (default: 127.0.0.1)
  ZMQ_ENDPOINT                — Gateway ZMQ PUB (default: derived from GATEWAY_MESH_IP)
  ZMQ_CMD_ENDPOINT            — Gateway ZMQ PULL (default: derived from GATEWAY_MESH_IP)
  WS_HOST                     — WebSocket bind host (default: 0.0.0.0)
  WS_PORT                     — WebSocket bind port (default: 8765)
  STATE_BROADCAST_INTERVAL_MS — Broadcast interval in ms (default: 100)
  STALE_DRONE_TIMEOUT_S       — Remove drones not seen for N seconds (default: 60)
"""

import asyncio
import logging
import os
import signal
import sys

from digital_twin import DigitalTwin
from ws_server import WSServer
from zmq_handler import ZMQHandler

# ---------------------------------------------------------------------------
# Configuration
# ---------------------------------------------------------------------------
_GATEWAY_IP      = os.environ.get("GATEWAY_MESH_IP", "127.0.0.1")
ZMQ_ENDPOINT     = os.environ.get("ZMQ_ENDPOINT", f"tcp://{_GATEWAY_IP}:5556")
ZMQ_CMD_ENDPOINT = os.environ.get("ZMQ_CMD_ENDPOINT", f"tcp://{_GATEWAY_IP}:5555")
WS_HOST          = os.environ.get("WS_HOST", "0.0.0.0")
WS_PORT          = int(os.environ.get("WS_PORT", "8765"))
BROADCAST_MS     = int(os.environ.get("STATE_BROADCAST_INTERVAL_MS", "100"))
STALE_TIMEOUT    = float(os.environ.get("STALE_DRONE_TIMEOUT_S", "60"))

# ---------------------------------------------------------------------------
# Logging
# ---------------------------------------------------------------------------
logging.basicConfig(
    level=logging.INFO,
    format="%(asctime)s [%(name)s] %(levelname)s %(message)s",
    stream=sys.stdout,
)
logger = logging.getLogger("backend")


async def main():
    running = True

    def shutdown():
        nonlocal running
        running = False
        logger.info("Shutdown signal received")

    loop = asyncio.get_running_loop()
    for sig in (signal.SIGINT, signal.SIGTERM):
        loop.add_signal_handler(sig, shutdown)

    # Components
    twin = DigitalTwin()
    zmq_handler = ZMQHandler(ZMQ_ENDPOINT, ZMQ_CMD_ENDPOINT)

    async def cmd_callback(msg: dict):
        await zmq_handler.send_command(msg)

    ws = WSServer(host=WS_HOST, port=WS_PORT, cmd_callback=cmd_callback)

    # Start
    await zmq_handler.start()
    await ws.start()

    logger.info("========================================")
    logger.info("    SDR Backend (Digital Twin + WS)     ")
    logger.info("========================================")
    logger.info("  ZMQ SUB:       %s", ZMQ_ENDPOINT)
    logger.info("  ZMQ PUSH:      %s", ZMQ_CMD_ENDPOINT)
    logger.info("  WebSocket:     ws://%s:%d", WS_HOST, WS_PORT)
    logger.info("  Broadcast:     %d ms", BROADCAST_MS)
    logger.info("  Stale timeout: %d s", int(STALE_TIMEOUT))
    logger.info("========================================")

    # ---- Coroutines ----

    async def state_broadcast_loop():
        """Periodically broadcast Digital Twin state to all WS clients."""
        interval = BROADCAST_MS / 1000.0
        stats_counter = 0
        while running:
            await asyncio.sleep(interval)
            state = twin.get_state()
            await ws.broadcast_state(state)

            stats_counter += 1
            # Log stats every ~5 seconds
            if stats_counter >= int(5 / interval):
                zmq_stats = zmq_handler.stats
                logger.info(
                    "Stats: drones=%d, ws_clients=%d, zmq_rx=%d",
                    twin.drone_count,
                    ws.state_client_count,
                    zmq_stats["telemetry_received"],
                )
                stats_counter = 0

    async def stale_cleanup_loop():
        """Periodically remove stale drones from Digital Twin."""
        while running:
            await asyncio.sleep(10)
            removed = twin.remove_stale(STALE_TIMEOUT)
            if removed:
                logger.info("Removed stale drones: %s", removed)

    # Command response handler — forward result back to originating WS client
    async def on_cmd_resp(msg: dict):
        logger.info("Cmd response: %s", msg.get("id", "?"))
        await ws.send_cmd_response(msg)

    # Start all tasks
    tasks = [
        asyncio.create_task(zmq_handler.recv_loop(
            on_telemetry=twin.update_telemetry,
            on_cmd_resp=on_cmd_resp,
        )),
        asyncio.create_task(state_broadcast_loop()),
        asyncio.create_task(stale_cleanup_loop()),
    ]

    # Wait until shutdown
    while running:
        await asyncio.sleep(0.5)

    # Cleanup
    logger.info("Shutting down...")
    for t in tasks:
        t.cancel()
    await asyncio.gather(*tasks, return_exceptions=True)
    await ws.stop()
    await zmq_handler.stop()
    logger.info("Shutdown complete.")


if __name__ == "__main__":
    asyncio.run(main())
