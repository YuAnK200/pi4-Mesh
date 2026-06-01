---
title: macsec
type: concept
tags: [security, encryption, ieee-802.1ae]
sources: [raw/specs/SRS.md, raw/specs/SDS.md]
updated: 2026-04-14
---

# MACsec — IEEE 802.1AE Security

Media Access Control Security layer providing encryption and integrity.

## Position in Stack

`bat0` → `macsec0` → `mesh0`

MACsec sits between [[batman_adv]] and [[mesh_mac]].

## Encryption

- Algorithm: AES-GCM (128-bit or 256-bit)
- Provides: payload encryption + packet integrity (ICV)

## Frame Format (Air Interface)

```
[Vendor Hdr] [Ethernet Hdr (Clear)] [SecTag] [Encrypted Payload] [ICV]
```

- Outer Ethernet header remains **cleartext** for routing
- Payload is encrypted
- ICV (Integrity Check Value) prevents tampering

## Traffic Flow

### Egress (User → Net)
1. App sends cleartext UDP/TCP
2. Kernel routes to `macsec0`
3. MACsec encrypts payload, adds SecTag
4. [[mesh_mac]] maps dest MAC to Short ID, adds Vendor Header
5. Transmitted over air

### Ingress (Net → User)
1. [[mesh_mac]] strips Vendor Header, restores Ethernet Header
2. Passes to `macsec0` receive handler
3. MACsec validates ICV, decrypts payload
4. Cleartext passed to IP stack

## Related

- [[split_mac]] — security layer position in architecture
- [[mesh_mac]] — sits below MACsec
- [[batman_adv]] — sits above MACsec
