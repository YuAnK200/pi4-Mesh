# Index

Content catalog — maintained by LLM. Updated on every ingest.

---

## Wiki Pages

### overview
- [overview.md](wiki/overview.md) — Project overview and architecture stack

### entities
- [mesh_mac.md](wiki/entities/mesh_mac.md) — High MAC kernel driver
- [batman_adv.md](wiki/entities/batman_adv.md) — L2 mesh routing protocol
- [telemetry_server.md](wiki/entities/telemetry_server.md) — Monitoring & control system
- [kcp.md](wiki/entities/kcp.md) — Reliable UDP transport
- [mt7916.md](wiki/entities/mt7916.md) — MediaTek PCIe WiFi NIC

### concepts
- [split_mac.md](wiki/concepts/split_mac.md) — Split MAC architecture pattern
- [laa.md](wiki/concepts/laa.md) — Locally Administered Address mapping
- [macsec.md](wiki/concepts/macsec.md) — IEEE 802.1AE security
- [role_management.md](wiki/concepts/role_management.md) — Leader/Follower role assignment


### sources (66 pages)
### comparisons
_No wiki comparison pages yet (raw comparison data is in sources)._

---

## Raw Sources — Ingestion Status

### specs — 5/5 ✅

### guides — 3/3 ✅
- [dev-env.md](wiki/sources/dev-env.md) — SDRone development environment (Buildroot)
- [sdr_client_server_guide.md](wiki/sources/sdr_client_server_guide.md) — Build, deploy & test sdr-client/sdr-server (verified end-to-end)
- [20260426_ubuntu_24.04_migration.md](wiki/sources/20260426_ubuntu_24.04_migration.md) — Ubuntu 24.04 migration for MT7916 & mesh
### design — 14/14 ✅
### plans — 17/22 ⚠️
### reports — 27/29 ⚠️

**Total ingested: 66/73 raw .md sources (90%)**

## Tools

- [wiki_lint.sh](wiki_lint.sh) — Run to check wiki health and detect new raw sources
| Source | Wiki Page |
|--------|-----------|
| SRS | [SRS.md](wiki/sources/SRS.md) |
| SDS | [SDS.md](wiki/sources/SDS.md) |
| API_REFERENCE | [API_REFERENCE.md](wiki/sources/API_REFERENCE.md) |
| DEPLOYMENT_GUIDE | [DEPLOYMENT_GUIDE.md](wiki/sources/DEPLOYMENT_GUIDE.md) |
| user_manual | [user_manual.md](wiki/sources/user_manual.md) |
| 20260113_sdrone | [20260113_sdrone.md](wiki/sources/20260113_sdrone.md) |
| 20260121_batman_integrated_report | [20260121_batman_integrated_report.md](wiki/sources/20260121_batman_integrated_report.md) |
| 20260121_batman_report | [20260121_batman_report.md](wiki/sources/20260121_batman_report.md) |
| 20260207_sdr_mesh_telemetry_plan | [20260207_sdr_mesh_telemetry_plan.md](wiki/sources/20260207_sdr_mesh_telemetry_plan.md) |
| 20260207_telemetry_server | [20260207_telemetry_server.md](wiki/sources/20260207_telemetry_server.md) |
| 20260208_batman_telemetry_design | [20260208_batman_telemetry_design.md](wiki/sources/20260208_batman_telemetry_design.md) |
| 20260208_kcp_implementation_report | [20260208_kcp_implementation_report.md](wiki/sources/20260208_kcp_implementation_report.md) |
| 20260208_telemetry_server_v2 | [20260208_telemetry_server_v2.md](wiki/sources/20260208_telemetry_server_v2.md) |
| 20260210_remote_command_system | [20260210_remote_command_system_plan.md](wiki/sources/20260210_remote_command_system_plan.md) |
| 20260211_implementation_report | [20260211_implementation_report.md](wiki/sources/20260211_implementation_report.md) |
| 20260227_telemetry_server_v2_phase2 | [20260227_telemetry_server_v2_phase2_report.md](wiki/sources/20260227_telemetry_server_v2_phase2_report.md) |
| 20260228_telemetry_server_v2_phase3 | [20260228_telemetry_server_v2_phase3_report.md](wiki/sources/20260228_telemetry_server_v2_phase3_report.md) |
| 20260301_debug_report | [20260301_debug_report.md](wiki/sources/20260301_debug_report.md) |
| 20260301_deployment_report | [20260301_deployment_report.md](wiki/sources/20260301_deployment_report.md) |
| 20260301_phase3_frontend_report | [20260301_phase3_frontend_report.md](wiki/sources/20260301_phase3_frontend_report.md) |
| 20260305_fr_perf02_net_stats_plan | [20260305_fr_perf02_net_stats_plan.md](wiki/sources/20260305_fr_perf02_net_stats_plan.md) |
| 20260308_ip_plane | [20260308_ip_plane.md](wiki/sources/20260308_ip_plane.md) |
| 20260312_rssi_collection_plan | [20260312_rssi_collection_plan.md](wiki/sources/20260312_rssi_collection_plan.md) |
| 20260313_iperf_test_plan | [20260313_iperf_test_plan.md](wiki/sources/20260313_iperf_test_plan.md) |
| 20260313_multi_hop | [20260313_multi_hop.md](wiki/sources/20260313_multi_hop.md) |
| 20260313_nftables_issue | [20260313_nftables_issue.md](wiki/sources/20260313_nftables_issue.md) |
| 20260317_unicast_multicast_plan | [20260317_unicast_multicast_plan.md](wiki/sources/20260317_unicast_multicast_plan.md) |
| 20260317_unicast_test_plan | [20260317_unicast_test_plan.md](wiki/sources/20260317_unicast_test_plan.md) |
| 20260319_mesh_node_rejoin_test_plan | [20260319_mesh_node_rejoin_test_plan.md](wiki/sources/20260319_mesh_node_rejoin_test_plan.md) |
| 20260320_role_management_implementation_plan | [20260320_role_management_implementation_plan.md](wiki/sources/20260320_role_management_implementation_plan.md) |
| 20260320_video_streaming_test_plan | [20260320_video_streaming_test_plan.md](wiki/sources/20260320_video_streaming_test_plan.md) |
| 20260323_rejoin_single_path | [20260323_rejoin_single_path.md](wiki/sources/20260323_rejoin_single_path.md) |
| 20260324_compare_plan | [20260324_compare_plan.md](wiki/sources/20260324_compare_plan.md) |
| 20260324_rejoin_experiment_log | [20260324_rejoin_experiment_log.md](wiki/sources/20260324_rejoin_experiment_log.md) |
| 20260324_single_path_rejoin_plan | [20260324_single_path_rejoin_plan.md](wiki/sources/20260324_single_path_rejoin_plan.md) |
| 20260325_bcm_mesh_performance | [20260325_bcm_mesh_performance.md](wiki/sources/20260325_bcm_mesh_performance.md) |
| 20260325_bcm_receiver_comparison | [20260325_bcm_receiver_comparison.md](wiki/sources/20260325_bcm_receiver_comparison.md) |
| 20260325_drone16_kernel_upgrade | [20260325_drone16_kernel_upgrade.md](wiki/sources/20260325_drone16_kernel_upgrade.md) |
| 20260325_mesh_bidirectional_comparison | [20260325_mesh_bidirectional_comparison.md](wiki/sources/20260325_mesh_bidirectional_comparison.md) |
| 20260325_mesh_performance_comparison | [20260325_mesh_performance_comparison.md](wiki/sources/20260325_mesh_performance_comparison.md) |
| 20260325_usb_nic_comparison_plan | [20260325_usb_nic_comparison_plan.md](wiki/sources/20260325_usb_nic_comparison_plan.md) |
| 20260326_bandwidth_comparison | [20260326_bandwidth_comparison.md](wiki/sources/20260326_bandwidth_comparison.md) |
| 20260327_mt7916_driver | [20260327_mt7916_driver.md](wiki/sources/20260327_mt7916_driver.md) |
| 20260328_mt7916_driver_compile | [20260328_mt7916_driver_compile.md](wiki/sources/20260328_mt7916_driver_compile.md) |
| 20260328_mt7916_performance | [20260328_mt7916_performance.md](wiki/sources/20260328_mt7916_performance.md) |
| 20260328_wifi_nic_comparison | [20260328_wifi_nic_comparison.md](wiki/sources/20260328_wifi_nic_comparison.md) |
| 20260328_wifi_test_plan | [20260328_wifi_test_plan.md](wiki/sources/20260328_wifi_test_plan.md) |
| 20260414_mt7916_problem | [20260414_mt7916_problem.md](wiki/sources/20260414_mt7916_problem.md) |
| 20260420_kcp_traffic_sim_plan | [20260420_kcp_traffic_sim_plan.md](wiki/sources/20260420_kcp_traffic_sim_plan.md) |
| 20260422_mt7612u_ibss_test | [20260422_mt7612u_ibss_test.md](wiki/sources/20260422_mt7612u_ibss_test.md) |
| 20260422_mt7916_mesh_bandwidth_test | [20260422_mt7916_mesh_bandwidth_test.md](wiki/sources/20260422_mt7916_mesh_bandwidth_test.md) |
| 20260426_kcp_multicast_multi_node_test_report | [20260426_kcp_multicast_multi_node_test_report.md](wiki/sources/20260426_kcp_multicast_multi_node_test_report.md) |

| 20260428_mcast_loss_optimization_plan | [20260428_mcast_loss_optimization_plan.md](wiki/sources/20260428_mcast_loss_optimization_plan.md) |
| 20260428_mixed_traffic_test_plan | [20260428_mixed_traffic_test_plan.md](wiki/sources/20260428_mixed_traffic_test_plan.md) |
| 20260426_ubuntu_24.04_migration | [20260426_ubuntu_24.04_migration.md](wiki/sources/20260426_ubuntu_24.04_migration.md) |
| 20260428_drone5_mt7916_mesh_debug | [20260428_drone5_mt7916_mesh_debug.md](wiki/sources/20260428_drone5_mt7916_mesh_debug.md) |
| 20260430_kcp_bug_fix | [20260430_kcp_bug_fix.md](wiki/sources/20260430_kcp_bug_fix.md) |
| 20260430_kcp_desync_root_cause | [20260430_kcp_desync_root_cause.md](wiki/sources/20260430_kcp_desync_root_cause.md) |
| 20260430_kcp_server_bug_fix | [20260430_kcp_server_bug_fix.md](wiki/sources/20260430_kcp_server_bug_fix.md) |
| VIDEO_LATENCY_TEST_REPORT | [VIDEO_LATENCY_TEST_REPORT.md](wiki/sources/VIDEO_LATENCY_TEST_REPORT.md) |
| VIDEO_STREAMING_TEST_PLAN | [VIDEO_STREAMING_TEST_PLAN.md](wiki/sources/VIDEO_STREAMING_TEST_PLAN.md) |
| VIDEO_STREAMING_TEST_RESULTS | [VIDEO_STREAMING_TEST_RESULTS.md](wiki/sources/VIDEO_STREAMING_TEST_RESULTS.md) |
| dev-env | [dev-env.md](wiki/sources/dev-env.md) |
| mesh_rejoin_report | [mesh_rejoin_report.md](wiki/sources/mesh_rejoin_report.md) |
| multicast_test_presentation | [multicast_test_presentation.md](wiki/sources/multicast_test_presentation.md) |
| multicast_test_report | [multicast_test_report.md](wiki/sources/multicast_test_report.md) |
### comparisons
_No wiki comparison pages yet (raw comparison data is in sources)._

---

## Raw Sources — Ingestion Status

### specs — 5/5 ✅

### guides — 2/2 ✅
- [dev-env.md](wiki/sources/dev-env.md) — SDRone development environment (Buildroot)
- [sdr_client_server_guide.md](wiki/sources/sdr_client_server_guide.md) — Build, deploy & test sdr-client/sdr-server (verified end-to-end)
### design — 14/14 ✅
### plans — 13/13 ✅
### reports — 24/24 ✅


**Total ingested: 57/57 raw .md sources (100%)**

## Tools

- [wiki_lint.sh](wiki_lint.sh) — Run to check wiki health and detect new raw sources
