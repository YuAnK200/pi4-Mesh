#!/usr/bin/env python3
"""
Digital Twin — in-memory state manager for all connected drones.

Maintains a per-drone snapshot updated from ZMQ telemetry messages.
Thread-safe via asyncio (single-threaded event loop).
"""

import time
from dataclasses import dataclass, field
from typing import Any


@dataclass
class DroneState:
    """Snapshot of a single drone."""

    drone_ip: str
    drone_id: str = ""
    last_seen: float = 0.0  # epoch seconds
    mesh_iface: str = ""
    originators: list[dict] = field(default_factory=list)
    neighbors: list[dict] = field(default_factory=list)
    trans_global: list[dict] = field(default_factory=list)
    trans_local: list[dict] = field(default_factory=list)
    originators_ok: bool = False
    neighbors_ok: bool = False
    trans_global_ok: bool = False
    trans_local_ok: bool = False
    net_stats: dict = field(default_factory=dict)

    net_rates: dict = field(
        default_factory=lambda: {
            "tx_bps": 0,
            "rx_bps": 0,
            "tx_pps": 0,
            "rx_pps": 0,
            "tx_drop_rate": 0,
            "rx_drop_rate": 0,
        }
    )
    wifi_stats: list[dict] = field(default_factory=list)
    gps: dict = field(default_factory=dict)
    battery: dict = field(default_factory=dict)

    def to_dict(self) -> dict[str, Any]:
        return {
            "drone_ip": self.drone_ip,
            "drone_id": self.drone_id,
            "last_seen": self.last_seen,
            "mesh_iface": self.mesh_iface,
            "originators": self.originators,
            "neighbors": self.neighbors,
            "trans_global": self.trans_global,
            "trans_local": self.trans_local,
            "originators_ok": self.originators_ok,
            "neighbors_ok": self.neighbors_ok,
            "trans_global_ok": self.trans_global_ok,
            "trans_local_ok": self.trans_local_ok,
            "net_stats": self.net_stats,
            "net_rates": self.net_rates,
            "wifi_stats": self.wifi_stats,
            "gps": self.gps,
            "battery": self.battery,
            "online": (time.time() - self.last_seen) < 30,
        }


class DigitalTwin:
    """In-memory state of the entire drone fleet."""

    def __init__(self):
        self._drones: dict[str, DroneState] = {}  # key = source_ip

    def update_telemetry(self, source_ip: str, payload: dict) -> None:
        """Update drone state from a telemetry payload."""
        if source_ip not in self._drones:
            self._drones[source_ip] = DroneState(drone_ip=source_ip)

        d = self._drones[source_ip]
        d.last_seen = time.time()
        d.mesh_iface = payload.get("mesh_iface", d.mesh_iface)
        d.originators = payload.get("originators", d.originators)
        d.neighbors = payload.get("neighbors", d.neighbors)
        d.trans_global = payload.get("trans_global", d.trans_global)
        d.trans_local = payload.get("trans_local", d.trans_local)
        d.originators_ok = payload.get("originators_ok", d.originators_ok)
        d.neighbors_ok = payload.get("neighbors_ok", d.neighbors_ok)
        d.trans_global_ok = payload.get("trans_global_ok", d.trans_global_ok)
        d.trans_local_ok = payload.get("trans_local_ok", d.trans_local_ok)
        d.net_stats = payload.get("net_stats", d.net_stats)

        d.net_rates = payload.get("net_rates", d.net_rates)
        d.wifi_stats = payload.get("wifi_stats", d.wifi_stats)
        d.gps = payload.get("gps", d.gps)
        d.battery = payload.get("battery", d.battery)

    def get_state(self) -> dict[str, Any]:
        """Return full fleet snapshot."""
        return {
            "timestamp": time.time(),
            "drone_count": len(self._drones),
            "drones": {ip: d.to_dict() for ip, d in self._drones.items()},
        }

    def get_drone(self, ip: str) -> DroneState | None:
        return self._drones.get(ip)

    def remove_stale(self, timeout_s: float = 60.0) -> list[str]:
        """Remove drones not seen for > timeout_s. Returns list of removed IPs."""
        now = time.time()
        stale = [
            ip for ip, d in self._drones.items() if (now - d.last_seen) > timeout_s
        ]
        for ip in stale:
            del self._drones[ip]
        return stale

    @property
    def drone_count(self) -> int:
        return len(self._drones)
