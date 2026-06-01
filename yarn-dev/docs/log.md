# Log

Append-only record of wiki operations.

## [2026-04-14] restructure | Migrated to LLM Wiki architecture

- Moved all categorized docs into `raw/` (specs, guides, design, reports, plans, experiments, comparisons, outputs)
- Created `wiki/` layer with entities, concepts, sources, comparisons
- Created AGENTS.md schema
- Created this log

## [2026-04-14] ingest | Core specs (SRS, SDS, API_REF, DEPLOY_GUIDE)

- Created entities: [[mesh_mac]], [[batman_adv]], [[telemetry_server]], [[kcp]]
- Created concepts: [[split_mac]], [[laa]], [[macsec]]
- Created source summaries: SRS, SDS, API_REFERENCE, DEPLOYMENT_GUIDE
- Updated overview.md with full architecture stack
- Updated index.md with ingestion status (4/69 sources ingested)

## [2026-04-14] ingest | Design docs + Reports + Comparisons + key Plans

- Created entity: [[mt7916]]
- Created concept: [[role_management]]
- Created 30 source summaries covering all design/, reports/, comparisons/, and key plans/
- Updated index.md (44/69 sources ingested, 64%)
- Remaining: 10 plans, 1 guide, 1 experiment, 1 user_manual

## [2026-04-14] ingest | Complete all remaining raw sources (100%)

- Created 22 more wiki source pages (plans, experiments, guides, remaining design/comparisons)
- Created wiki_lint.sh — automated lint script for wiki health check and new file detection
- Updated AGENTS.md with lint and new file detection instructions
- Progress: 56/56 raw sources ingested (100%)


## [2026-04-28] new plan | Mesh multicast loss optimization test plan

- Created `docs/raw/plans/20260428_mcast_loss_optimization_plan.md`
- One-variable-at-a-time test of 12 strategies to solve edge node >60% multicast loss
- Winner: `batctl meshif bat0 hop_penalty 5` achieves <2% loss on all nodes at full 2 Mbps
- Updated index.md and log.md

## [2026-04-28] new plan | Mixed traffic (flight control + video streaming) test plan

- Created `docs/raw/plans/20260428_mixed_traffic_test_plan.md`
- Simultaneous load: 10Hz 70B multicast (flight control) + video streaming (720p/1080p/2K/4K)
- Key question: Does video congestion starve the critical control channel?
- References `20260416_video_stream_capacity_test` for video methodology
- Updated index.md and log.md

## [2026-05-06] setup | Mixed traffic test infrastructure

- Created `scripts/mixed_traffic_test/run_mixed_traffic_test.sh` - main test orchestrator
- Directory structure: `scripts/mixed_traffic_test/YYYYMMDD_HHMMSS/` for results
- Phases: phase0 (iperf3 unicast baseline), phase1 (7 concurrent), phase2 (video only), phase3 (mixed)
- Updated test plan with correct directory structure

## [2026-05-06] test run | Mixed traffic test execution

- Phase 0: Per-link unicast baseline - all drones achieved ~3 Mbps with <0.2% loss
- Phase 1: 7 concurrent unicast - mixed results, some edge nodes (153, 155, 156, 157) showed high loss due to mesh contention
- Phase 3: Mixed traffic (control only) - 0% loss on all nodes with multicast route configured
- Phase 2: Video streaming - infrastructure ready, 7/7 ffmpeg senders started successfully for 720p/1080p/2k tests
- Video file distributed to all 7 drones, RTP streaming tested successfully

## [2026-05-07] feature | KCP wire format: msgpack + zstd(msgpack)

- Created `docs/raw/plans/20260507_kcp_payload_compression_plan.md`
- V1 implemented: `WireFormat::MSGPACK` (magic `0xC1`), short envelope keys, JSON/msgpack
  auto-sniffing decoder. Telemetry payload 2170 B → 1700 B (~22%).
- V2 implemented: `WireFormat::ZSTD_MSGPACK` (magic `0xC2`), level-3 zstd over msgpack envelope.
  Realistic 4-mesh telemetry: JSON 2002 B → MP 1572 B → ZSTD_MP 334 B (~5× over plain msgpack,
  ~6× over JSON). Almost all telemetry now fits in single 1200 B KCP MTU.
- ZMQ downstream (zmq-bridge / backend / Grafana) kept on JSON; small ctrl messages
  (CMD_REQUEST / CMD_RESPONSE / REGISTER*) kept on plain msgpack.
- All 53 unit + integration tests pass.
- §10 of plan documents two TODOs awaiting reviewer signoff:
  1. zstd dictionary training (target: extra ~30% on small payloads)
  2. wire format config-ization (runtime switchable JSON / msgpack / zstd_msgpack)
- Commits on branch `20-kcp-payload-compression-json-to-messagepack-migration`:
  V1 = `39439971`, V2 = `bf529c96`.

## [2026-05-11] feat | sdr-client FC telemetry UDP source (V1, GPS+Battery)

- Plan: `docs/raw/plans/20260506_gps_udp_integration_plan.md`
- New `sdr::FcTelemetryCollector` (`src/fc/`): UDP server thread + mutex snapshot,
  pure pass-through, drops oversize (> 2 KB) / non-object / malformed packets.
- `ClientConfig` gains `fc_bind_ip` / `fc_udp_port` / `fc_stale_ms` (defaults
  `0.0.0.0:20000`, 5 s) + `configs/client.json` `fc_telemetry` block.
- `sdr_client/main.cpp` does **top-level merge** of the snapshot into TELEMETRY
  payload (so `payload.gps` / `payload.battery` are siblings of `net_stats`),
  with a reserved-key blacklist (`drone_id`, `role`, batman fields, …) so a
  misbehaving bridge cannot spoof identity. Stale snapshots are skipped.
- Pass-through ride on the existing `WireFormat::ZSTD_MSGPACK`; observed wire
  size went from 222 B (no FC) → ~320 B (gps + battery) — well within MTU.
- New `scripts/fake_fc_sender.py` for local e2e injection.
- 6 new unit tests (`tests/unit/fc_telemetry_collector_test.cpp`); ctest 59/59
  green. E2E verified end-to-end against `sdr_server` ZMQ PUB:
  - gps + battery present in payload (drone_id NOT overwritten)
  - 7 s after sender stops → no `gps`/`battery` in any of next 7 telemetries
  - port 20000 squatted → client logs `bind ... Address already in use` and
    continues running, telemetry sans FC fields.
- V2 (multi-source: MAVLink UART / UDP) deferred — see plan §4.
   - Companion plan `docs/raw/plans/20260506_zmq_bridge_compression_plan.md`
     (server → bridge zstd-msgpack) drafted but not yet implemented.

## [2026-05-11] docs | Add comprehensive sdr-client/sdr-server guide

- Created new guide: `docs/raw/guides/sdr_client_server_guide.md`
- Complete build/deploy/test documentation covering:
  - Prerequisites (native & ARM cross-compile)
  - CMake options, build scripts
  - Standalone, fleet, and Docker Compose deployment
  - Unit/integration tests, traffic simulation, mesh performance tests
  - Configuration reference (KCP parameters, client/server settings)
  - Architecture diagram and data flow
  - Network ports, CLI reference, troubleshooting
- Updated `docs/index.md`: guides → 1/2 ✅ (pending ingestion)
- Guide links to related entities: [[telemetry_server]], [[kcp]], [[batman_adv]]

## [2026-05-11] verify | End-to-end deployment test of sdr-telemetry

**Test setup:**
- Gateway: `10.101.129.2` (x86_64, Intel i7-8559U)
- Drones: drone-150 — drone-157 (8 nodes, ARM64)
- Network: 10.101.129.0/24 (management), 10.0.0.0/24 (batman mesh)

**Verified workflow:**

1. **ARM build** → `./scripts/build_arm.sh` → `build_arm/bin/sdr_client` (ARM64)
2. **Fleet deploy** → `./scripts/deploy_all.sh deploy` → copied to all 8 drones
3. **Start services** → `./scripts/deploy_all.sh start` → batman mesh + sdr_client launched
4. **Gateway** → x86_64 `sdr_server` deployed to `10.101.129.2`, listening on UDP 12345
5. **Telemetry pipeline verified:**
   - Gateway log: `Active sessions: 8, Registered drones: 8`
   - Continuous TELEMETRY messages from all 8 drones (payload 5–13 KB each)
   - Backend (Python digital twin, port 8766) receiving via ZMQ: `drones=8, zmq_rx=300+`
6. **Data path:** `sdr_client` (drone) → KCP/UDP → `sdr_server` (gateway) → ZMQ PUB → `backend` → WebSocket

**Issues encountered & resolved:**
- Port 12345 conflict: old zombie sdr_server (PID 904743) holding socket — resolved by killing parent tmux session
- Port 8765 conflict: auto-respawning backend process — worked around by using WS_PORT=8766
- ARM/x86_64 binary mismatch initially deployed to gateway — corrected to use `build/bin/` for x86_64

**Documentation updates:**
- Guide corrected to clarify `deploy_all.sh` depends on `build_arm.sh` (copies from `build_arm/bin/`)
- Added "Build Dependency Matrix" table
- Added SSH remote gateway deployment instructions (Option B)
- Added comprehensive Verification section with `batctl`, log-checking, and stats commands
- Added Troubleshooting entries: port conflicts, zombie processes, backend ZMQ connectivity
- Quick-start cheat sheet extended with full fleet deployment sequence

**Next steps:**
- Guide ingestion into wiki pending (`docs/raw/guides/sdr_client_server_guide.md` → `wiki/sources/`)
- Consider systemd service setup for `sdr_server` on gateway (currently nohup)
- Optional: full stack (QuestDB + Grafana) integration test
- To process into wiki: run `/graphify docs/raw/guides/sdr_client_server_guide.md`

## [2026-05-11] ingest | sdr_client_server_guide (wiki source page)

- Created wiki source: `wiki/sources/sdr_client_server_guide.md`
- Summary captures: build matrix (x86_64 vs ARM), fleet deployment workflow (build_arm.sh → deploy_all.sh → verification), verified with 8-drone deployment to 10.101.129.150–157, gateway 10.101.129.2
- Cross-references: [[telemetry_server]], [[kcp]], [[batman_adv]]
- Sections: prerequisites, building, deployment (single/remote/fleet/Docker), testing (59 tests + traffic + mesh perf), configuration, architecture, ports, CLI, troubleshooting (12 scenarios)
- Verification: batctl o, "Active sessions: 8" in gateway log, TELEMETRY 8 lines/sec, backend Stats: drones=8
- Troubleshooting from real issues: zombie port 12345, port 8765 conflict, ZMQ endpoint, mock_client limits, ARM binary errors, mesh recovery
- index.md updated: guides 3/3 ✅, plans 17/22 ⚠️, reports 27/29 ⚠️, total 66/73 (90%)
- Guide links: telemetry_server (gateway), kcp (UDP), batman_adv (mesh)

## [2026-05-12] feat | fake_fc_sender ported to C++ + integrated into deploy

- Added `src/fc/fake_fc_sender_main.cpp` — C++17 port of `scripts/fake_fc_sender.py` (FC GPS/Battery JSON UDP injector for V1 FC telemetry source per `docs/raw/plans/20260506_gps_udp_integration_plan.md`)
- Behaviour mirrored: slow circular drift (`cos/sin(t·0.1) · 3e-4`), ~1 mV/s voltage drain (floor 13.5 V), per-packet jitter (lat/lon ±1e-6, alt ±0.2 m), `--target/--rate/--lat/--lon/--alt/--voltage` flags, SIGINT/SIGTERM clean shutdown
- `CMakeLists.txt`: new `fake_fc_sender` executable (`src/fc/fake_fc_sender_main.cpp`, links `nlohmann_json`); install rule → `bin/fake_fc_sender`
- `scripts/deploy_all.sh::deploy_one`: scp `build_arm/bin/fake_fc_sender` to every drone alongside `sdr_client` → `/usr/local/bin/fake_fc_sender` (chmod +x)
- Verification: x86 Release build of `fake_fc_sender` OK; loopback smoke test (Python UDP listener on :24010) received 5 well-formed packets at 20 Hz with `gps.{latitude,longitude,altitude}` + `battery.{voltage,current}`
- Operational note: `deploy_all.sh deploy` reads from `build_arm/bin/`, so `./scripts/build_arm.sh` must run first to produce the ARM binary before fleet deploy
