---
title: laa
type: concept
tags: [addressing, mac, mapping]
sources: [raw/specs/SRS.md, raw/specs/SDS.md]
updated: 2026-04-14
---

# LAA — Locally Administered Address

Address mapping scheme converting standard 6-byte Ethernet MACs to 2-byte Short IDs for the air interface.

## Why?

The SDR air interface uses a compact 2-byte addressing scheme to save bandwidth. Standard Ethernet uses 6-byte MACs. LAA bridges this gap.

## Mapping

| Type | Format | Example |
|------|--------|---------|
| UAA (Global MAC) | `02:00:00:00:HH:LL` | `02:00:00:00:00:65` |
| Short ID | `HH:LL` (2 bytes) | `0x0065` |

## Implementation

[[mesh_mac]] maintains a hashtable (`mac_map`) for bidirectional lookup:
- Ethernet MAC → Short ID (Tx path, `ndo_start_xmit`)
- Short ID → Ethernet MAC (Rx path, `rx_handler`)

## Air Interface Frame

```
[Vendor Header: dst_id(2) + src_id(2) + type(1) + seq(1) + len(2)] [Ethernet Frame]
```

## Related

- [[mesh_mac]] — implements LAA mapping
- [[split_mac]] — architecture that requires this bridging
