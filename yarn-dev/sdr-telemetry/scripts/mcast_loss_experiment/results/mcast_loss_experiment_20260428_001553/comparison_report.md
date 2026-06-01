# Multicast Loss Experiment Report

## Experiment Design
- **Principle**: One variable at a time
- **Baseline**: drone-10 (10.0.0.10) sender, 500pps, 500B
- **Variables**:
  1. Sender position (drone-10 → gateway)
  2. Packet size (500B → 250B)
  3. Packet rate (500pps → 250pps)
  4. Buffer size (default → increased)

## Results Summary


| Experiment | Node | Loss % | Transfer (MB) | Bandwidth (Mbps) |
|------------|------|--------|---------------|------------------|
| baseline | drone-11 | 36 | N/A | .488 |
| baseline | drone-150 | 0 | N/A | .840 |
| baseline | drone-153 | ERROR | ERROR | ERROR |
| baseline | drone-154 | 0.04 | 7.15 | 1.70 |
| baseline | drone-155 | ERROR | ERROR | ERROR |
| baseline | drone-156 | ERROR | ERROR | ERROR |
| baseline | drone-157 | ERROR | ERROR | ERROR |
| var1_gateway_sender | drone-11 | 60 | 2.89 | 1.61 |
| var1_gateway_sender | drone-150 | 60 | 2.85 | 1.58 |
| var1_gateway_sender | drone-153 | 60 | 2.85 | 1.59 |
| var1_gateway_sender | drone-154 | 65 | 2.54 | 1.40 |
| var1_gateway_sender | drone-155 | 63 | 2.67 | .850 |
| var1_gateway_sender | drone-156 | 60 | 2.84 | 1.56 |
| var1_gateway_sender | drone-157 | 67 | 2.36 | 1.33 |
| var2_pkt_size_250b | drone-11 | 0.61 | 3.56 | .989 |
| var2_pkt_size_250b | drone-150 | 0.46 | 3.56 | .989 |
| var2_pkt_size_250b | drone-153 | 0.49 | 3.56 | .989 |
| var2_pkt_size_250b | drone-154 | 2.9 | 3.47 | .964 |
| var2_pkt_size_250b | drone-155 | 23 | 2.75 | .763 |
| var2_pkt_size_250b | drone-156 | 5.1 | 3.39 | .944 |
| var2_pkt_size_250b | drone-157 | 23 | 2.75 | .763 |
| var3_rate_250pps | drone-11 | 0 | 3.58 | 1.00 |
| var3_rate_250pps | drone-150 | 0 | 3.58 | 1.00 |
| var3_rate_250pps | drone-153 | 0 | 3.58 | 1.00 |
| var3_rate_250pps | drone-154 | 0 | 3.58 | 1.00 |
| var3_rate_250pps | drone-155 | 0 | 3.58 | 1.00 |
| var3_rate_250pps | drone-156 | 0.027 | 3.58 | 1.000 |
| var3_rate_250pps | drone-157 | 0.027 | 3.58 | 1.000 |
| var4_buffer_increase | drone-11 | 17 | 5.94 | 1.65 |
| var4_buffer_increase | drone-150 | 19 | 5.82 | 1.62 |
| var4_buffer_increase | drone-153 | 19 | 5.80 | 1.61 |
| var4_buffer_increase | drone-154 | 29 | 5.11 | 1.42 |
| var4_buffer_increase | drone-155 | 20 | 5.71 | 1.58 |
| var4_buffer_increase | drone-156 | 21 | 5.65 | 1.57 |
| var4_buffer_increase | drone-157 | 21 | 5.65 | 1.57 |

## Analysis

See /home/k200/workspace/yarn/sdr-telemetry/scripts/mcast_loss_experiment/results/mcast_loss_experiment_20260428_001553/summary.csv for raw data.
