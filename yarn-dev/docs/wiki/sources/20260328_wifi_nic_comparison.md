---
title: "WiFi NIC Comprehensive Comparison"
type: source
tags: [comparison, wifi, comprehensive]
sources: [raw/reports/20260328_wifi_nic_comparison.md]
updated: 2026-04-14
---

# WiFi NIC Comprehensive Comparison — Summary

**Date:** 2026-03-28

## Summary
Full NIC comparison: BCM4345 best at 20MHz, MT7612U supports VHT-IBSS up to 80MHz (242Mbps UDP), MT7916 limited to 20MHz; only MT7612U enables HT40/80MHz in IBSS.

## Key Findings
- BCM4345: Best performance at 20MHz IBSS (48.9Mbps TCP)
- MT7612U: Only NIC supporting VHT-IBSS up to 80MHz (242Mbps UDP theoretical)
- MT7916: Limited to 20MHz in IBSS, underperforms BCM4345
- Only MT7612U enables HT40/80MHz channel widths in IBSS mode
- Trade-off between reliability (BCM) and bandwidth (MT7612U)

## Links
→ [[mt7916]], [[batman_adv]]
