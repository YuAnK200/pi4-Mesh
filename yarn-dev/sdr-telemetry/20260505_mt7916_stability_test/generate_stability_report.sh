#!/bin/bash
#
# Generate stability test report from results directory
#
set -e
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

if [ $# -lt 1 ]; then
    echo "Usage: $0 <results_directory>"
    echo "Example: $0 results/mt7916_batman_20260505_200000"
    exit 1
fi

RESULTS_DIR="$1"
if [ ! -d "$RESULTS_DIR" ]; then
    echo "Error: Directory not found: $RESULTS_DIR"
    exit 1
fi

REPORT="${RESULTS_DIR}/REPORT.md"

cat > "$REPORT" << 'EOF'
# MT7916 Batman-adv Stability Test Report

**Test Date**: $(basename "$RESULTS_DIR" | sed 's/^mt7916_batman_//')
**DUT**: drone-5 (10.101.129.5) <-> drone-16 (10.101.129.16)
**Interface**: bat0 (MT7916, channel 36, 802.11s mesh)
**Kernel**: 6.8.0-1052-raspi
**batman-adv**: 2024.0

---

## Executive Summary

| Metric | Result | Pass/Fail |
|--------|--------|-----------|
| 80MHz Throughput | TBD Mbps | (≥600 Mbps) |
| 40MHz Throughput | TBD Mbps | (≥350 Mbps) |
| 20MHz Throughput | TBD Mbps | (≥15 Mbps) |
| Ping Avg Latency | TBD ms | (<3 ms) |
| Ping Loss | TBD % | (<0.5%) |
| Restart Recovery (avg) | TBD s | (<10 s) |
| Multi-Stream scaling | TBD | (≥3.5×) |
| UDP loss @800Mbps | TBD % | (<2%) |
| Long-run stability | TBD | (no crash) |

EOF

# Append results from each CSV
echo "" >> "$REPORT"
echo "## 1. Baseline Throughput (TC-01)" >> "$REPORT"
if [ -f "${RESULTS_DIR}/summary_throughput.csv" ]; then
    echo '```' >> "$REPORT"
    column -t -s, "${RESULTS_DIR}/summary_throughput.csv" >> "$REPORT"
    echo '```' >> "$REPORT"
fi

echo "" >> "$REPORT"
echo "## 2. Ping Stability (TC-02)" >> "$REPORT"
if [ -f "${RESULTS_DIR}/ping_summary.csv" ]; then
    echo '```' >> "$REPORT"
    column -t -s, "${RESULTS_DIR}/ping_summary.csv" >> "$REPORT"
    echo '```' >> "$REPORT"
fi

echo "" >> "$REPORT"
echo "## 3. Restart Recovery (TC-03)" >> "$REPORT"
if [ -f "${RESULTS_DIR}/restart_times.csv" ]; then
    AVG=$(awk -F, 'NR>1{sum+=$2}END{printf "%.1f",sum/(NR-1)}' "${RESULTS_DIR}/restart_times.csv")
    MAX=$(awk -F, 'NR>1{if($2>max)max=$2}END{print max}' "${RESULTS_DIR}/restart_times.csv")
    MIN=$(awk -F, 'NR>1{if(min==""||$2<min)min=$2}END{print min}' "${RESULTS_DIR}/restart_times.csv")
    echo "Average: ${AVG}s, Min: ${MIN}s, Max: ${MAX}s" >> "$REPORT"
    echo "" >> "$REPORT"
    echo "| Cycle | Time (s) | Status |" >> "$REPORT"
    echo "|-------|----------|--------|" >> "$REPORT"
    tail -n +2 "${RESULTS_DIR}/restart_times.csv" | while IFS=, read c t s; do
        echo "| $c | $t | $s |" >> "$REPORT"
    done
fi

echo "" >> "$REPORT"
echo "## 4. Bandwidth Switching (TC-04)" >> "$REPORT"
if [ -f "${RESULTS_DIR}/switching.csv" ]; then
    echo '```' >> "$REPORT"
    column -t -s, "${RESULTS_DIR}/switching.csv" >> "$REPORT"
    echo '```' >> "$REPORT"
fi

echo "" >> "$REPORT"
echo "## 5. Multi-Stream (TC-05)" >> "$REPORT"
if [ -f "${RESULTS_DIR}/multistream.csv" ]; then
    echo '```' >> "$REPORT"
    column -t -s, "${RESULTS_DIR}/multistream.csv" >> "$REPORT"
    echo '```' >> "$REPORT"
fi

echo "" >> "$REPORT"
echo "## 6. UDP Stress (TC-06)" >> "$REPORT"
if [ -f "${RESULTS_DIR}/udp.csv" ]; then
    echo '```' >> "$REPORT"
    column -t -s, "${RESULTS_DIR}/udp.csv" >> "$REPORT"
    echo '```' >> "$REPORT"
fi

echo "" >> "$REPORT"
echo "## 7. Long-run Test (TC-07)" >> "$REPORT"
if [ -f "${RESULTS_DIR}/throughput_timeline.txt" ]; then
    AVG=$(awk '{sum+=$1}END{printf "%.1f", sum/NR}' "${RESULTS_DIR}/throughput_timeline.txt")
    MAX=$(awk '{if($1>max)max=$1}END{print max}' "${RESULTS_DIR}/throughput_timeline.txt")
    MIN=$(awk '{if(min==""||$1<min)min=$1}END{print min}' "${RESULTS_DIR}/throughput_timeline.txt")
    echo "Average: ${AVG} Mbps, Max: ${MAX} Mbps, Min: ${MIN} Mbps" >> "$REPORT"
    echo "" >> "$REPORT"
    echo "```" >> "$REPORT"
    head -20 "${RESULTS_DIR}/throughput_timeline.txt" >> "$REPORT"
    echo "..." >> "$REPORT"
    tail -5 "${RESULTS_DIR}/throughput_timeline.txt" >> "$REPORT"
    echo '```' >> "$REPORT"
fi

echo "" >> "$REPORT"
echo "## 8. Kernel Messages (Warnings)" >> "$REPORT"
echo "Checking dmesg warnings during test period..." >> "$REPORT"
if command -v dmesg >/dev/null; then
    dmesg | tail -100 | grep -c WARNING >> "$REPORT" 2>/dev/null || echo "No dmesg access" >> "$REPORT"
fi

echo "" >> "$REPORT"
echo "## Appendix" >> "$REPORT"
echo "- Test script: \`sdr-telemetry/20260505_mt7916_stability_test/test_mt7916_batman_stability.sh\`" >> "$REPORT"
echo "- Sub-tests: \`sdr-telemetry/20260505_mt7916_stability_test/test_cases/[01-07]_*.sh\`" >> "$REPORT"
echo "- Environment: MT7916, channel 36, 80MHz, batman-adv 2024.0" >> "$REPORT"

echo "Report generated: $REPORT"
