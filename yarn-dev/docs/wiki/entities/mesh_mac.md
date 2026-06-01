---
title: mesh_mac
type: entity
tags: [kernel, driver, high-mac, sdr]
sources: [raw/specs/SRS.md, raw/specs/SDS.md]
updated: 2026-04-14
---

# mesh_mac — High MAC Kernel Driver

Kernel-level network driver bridging standard Linux networking with custom SDR hardware.

## Responsibility

Links Linux `net_device` stack with Vendor Low MAC / FPGA via [[split_mac]] architecture.

## Sub-components

- **Netlink Server** — handles `FY115_MESH_CTRL` commands from user space (Mgmt App)
- **LAA Mapper** — lookup table for Ethernet MAC ↔ Short ID ([[laa]])
- **Tx Path** (`ndo_start_xmit`) — encapsulates frames with Vendor Headers
- **Rx Path** (`rx_handler`) — decapsulates Vendor Headers, restores Ethernet Headers

## Data Structures

### sdr_mesh_dev
Main device struct: `netdev`, `mmio_base`, `irq`, `mac_map` (hashtable), `stats`, `frequency`, `tx_power`, `role_gateway`.

### vendor_header (Air Interface)
```
__le16 dst_id, src_id | u8 type | u8 seq_num | __le16 payload_len
```

## Netlink Interface (FY115_MESH_CTRL)

| Command | Direction | Description |
|---------|-----------|-------------|
| MESH_CMD_SET_CONFIG | User→Kernel | Set Freq, Power, Role |
| MESH_CMD_GET_CONFIG | User↔Kernel | Get current config |
| MESH_CMD_GET_STATS | User↔Kernel | Get RSSI, Throughput, Temp |
| MESH_CMD_EVENT | Kernel→User | Async HW failure / high temp |

## Related

- [[batman_adv]] — sits above mesh_mac in the stack
- [[macsec]] — encryption layer between batman-adv and mesh_mac
- [[split_mac]] — architectural pattern
- [[laa]] — address mapping scheme
