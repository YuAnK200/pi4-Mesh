#!/usr/bin/env python3
"""
Integration test for Phase 3 Backend.

Usage:
  # Terminal 1: Start fake Gateway PUB
  python3 test_publish.py --bind tcp://0.0.0.0:5556 --drones 2

  # Terminal 2: Start backend (native mode)
  cd ../backend && python3 backend.py

  # Terminal 3: Run this test
  python3 test_backend.py --ws ws://127.0.0.1:8765

Tests:
  1. Connect to /ws/state → verify Digital Twin state arrives
  2. Connect to /ws/cmd → send command → verify response
  3. Verify ZMQ PULL receives the forwarded command
"""

import argparse
import asyncio
import json
import sys
import time

import websockets
import zmq


async def test_state_subscription(ws_url: str, timeout: float = 10.0) -> bool:
    """Test /ws/state — expect at least one state broadcast with drone data."""
    print(f"\n[Test 1] State subscription ({ws_url}/ws/state)")
    print(f"  Waiting up to {timeout}s for state broadcast...")

    try:
        async with websockets.connect(f"{ws_url}/ws/state") as ws:
            start = time.time()
            while time.time() - start < timeout:
                try:
                    raw = await asyncio.wait_for(ws.recv(), timeout=2.0)
                    state = json.loads(raw)

                    drone_count = state.get("drone_count", 0)
                    drones = state.get("drones", {})
                    ts = state.get("timestamp", 0)

                    if drone_count > 0:
                        print(f"  ✅ Received state: {drone_count} drone(s), ts={ts:.1f}")
                        for ip, d in list(drones.items())[:3]:
                            print(f"     - {ip}: originators={len(d.get('originators', []))}, "
                                  f"neighbors={len(d.get('neighbors', []))}, "
                                  f"online={d.get('online', '?')}")
                        return True
                    # Empty state is OK, just keep waiting for drones
                except asyncio.TimeoutError:
                    continue

            print(f"  ❌ Timeout: no drone data received in {timeout}s")
            return False

    except Exception as e:
        print(f"  ❌ Connection error: {e}")
        return False


async def test_command_send(ws_url: str) -> bool:
    """Test /ws/cmd — send a command and verify acknowledgment."""
    print(f"\n[Test 2] Command send ({ws_url}/ws/cmd)")

    try:
        async with websockets.connect(f"{ws_url}/ws/cmd") as ws:
            cmd = {
                "action": "cmd",
                "target": "10.0.0.101",
                "command": "echo hello",
                "timeout_ms": 5000,
            }
            await ws.send(json.dumps(cmd))
            print(f"  Sent: {json.dumps(cmd)}")

            raw = await asyncio.wait_for(ws.recv(), timeout=5.0)
            resp = json.loads(raw)
            print(f"  Received: {json.dumps(resp)}")

            if resp.get("status") == "sent" and resp.get("id"):
                print(f"  ✅ Command acknowledged, id={resp['id']}")
                return True
            else:
                print(f"  ❌ Unexpected response: {resp}")
                return False

    except Exception as e:
        print(f"  ❌ Error: {e}")
        return False


async def test_invalid_command(ws_url: str) -> bool:
    """Test /ws/cmd — verify error for invalid commands."""
    print(f"\n[Test 3] Invalid command ({ws_url}/ws/cmd)")

    try:
        async with websockets.connect(f"{ws_url}/ws/cmd") as ws:
            # Missing target
            cmd = {"action": "cmd", "command": "echo hello"}
            await ws.send(json.dumps(cmd))
            raw = await asyncio.wait_for(ws.recv(), timeout=5.0)
            resp = json.loads(raw)
            if "error" in resp:
                print(f"  ✅ Got expected error: {resp['error']}")
                return True
            else:
                print(f"  ❌ Expected error, got: {resp}")
                return False

    except Exception as e:
        print(f"  ❌ Error: {e}")
        return False


async def run_tests(ws_url: str):
    print("=" * 50)
    print("  SDR Backend Integration Test (Phase 3)")
    print("=" * 50)
    print(f"  WebSocket URL: {ws_url}")

    results = {}
    results["state_subscription"] = await test_state_subscription(ws_url)
    results["command_send"] = await test_command_send(ws_url)
    results["invalid_command"] = await test_invalid_command(ws_url)

    print("\n" + "=" * 50)
    print("  Results")
    print("=" * 50)
    all_pass = True
    for name, passed in results.items():
        status = "✅" if passed else "❌"
        print(f"  {status} {name}")
        if not passed:
            all_pass = False

    print("=" * 50)
    if all_pass:
        print("  All tests passed! 🎉")
    else:
        print("  Some tests failed.")
    return all_pass


def main():
    parser = argparse.ArgumentParser(description="Backend integration test")
    parser.add_argument(
        "--ws",
        default="ws://127.0.0.1:8765",
        help="Backend WebSocket base URL (default: ws://127.0.0.1:8765)",
    )
    args = parser.parse_args()

    ok = asyncio.run(run_tests(args.ws))
    sys.exit(0 if ok else 1)


if __name__ == "__main__":
    main()
