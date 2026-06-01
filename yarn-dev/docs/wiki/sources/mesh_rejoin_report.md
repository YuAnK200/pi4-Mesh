---
title: "Mesh Rejoin Optimization Report"
type: source
tags: [report, mesh, rejoin, optimization]
sources: [raw/reports/mesh_rejoin_report.md]
updated: 2026-04-14
---

# Mesh Rejoin Optimization — Summary

**Date:** 2026-03-25

## Summary
Mesh rejoin optimization — root cause: OGM seq jump on bat0 recreate; fix: use `batctl if del/add` to preserve interface, recovery 10-21s → <1s (20x improvement).

## Key Findings
- Root cause: OGM sequence number jump when bat0 interface is recreated
- Fix: Use `batctl if del/add` instead of destroying/recreating interface
- Recovery time improved from 10-21s to <1s (20x improvement)
- Mesh stability significantly enhanced

## Links
→ [[batman_adv]]
