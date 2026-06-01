export interface NetStats {
  iface: string;
  tx_bytes: number;
  rx_bytes: number;
  tx_packets: number;
  rx_packets: number;
  tx_dropped: number;
  rx_dropped: number;
  tx_errors: number;
  rx_errors: number;
}


export interface NetStatsRates {
  tx_bps: number;
  rx_bps: number;
  tx_pps: number;
  rx_pps: number;
  tx_drop_rate: number;
  rx_drop_rate: number;
}

export interface DroneState {
  drone_ip: string;
  drone_id: string;
  last_seen: number;
  mesh_iface: string;
  originators: Originator[];
  neighbors: Neighbor[];
  trans_global: any[];
  trans_local: any[];
  originators_ok: boolean;
  neighbors_ok: boolean;
  trans_global_ok: boolean;
  trans_local_ok: boolean;
  net_stats: NetStats;

  net_rates: NetStatsRates;
  wifi_stats?: WifiStationInfo[];
  online: boolean;
  gps: {
    latitude: number;
    longitude: number;
    altitude: number;
  };
}

export interface Originator {
  orig_address: string;
  neigh_address: string;
  hard_ifname: string;
  last_seen_msecs: number;
  tq: number;
  throughput: number;
  best: boolean;
}

export interface Neighbor {
  neigh_address: string;
  hard_ifname: string;
  last_seen_msecs: number;
  throughput: number;
  signal_dbm?: number;
  tx_bitrate?: string;
}

export interface WifiStationInfo {
  mac: string;
  signal_dbm: number;
  tx_bitrate: string;
  rx_packets: number;
  tx_failed: number;
}

export interface FleetState {
  timestamp: number;
  drone_count: number;
  drones: { [ip: string]: DroneState };
}

export interface CommandRequest {
  action: string;
  target: string;
  command?: string;
  timeout_ms?: number;
  role?: string;
}

export interface CommandResponse {
  status: string;
  id: string;
  target?: string;
  error?: string;
  // Populated when status === 'completed'
  exit_code?: number;
  stdout?: string;
  stderr?: string;
  timed_out?: boolean;
  duration_ms?: number;
}

export interface Alarm {
  id: string;
  timestamp: number;
  source_ip: string;
  severity: 'critical' | 'warning' | 'info';
  message: string;
  acknowledged: boolean;
}

// D3 topology graph types
export interface TopoNode {
  id: string;
  label: string;
  online: boolean;
  tq_avg: number;
  rssi: number;       // Average RSSI in dBm from wifi_stats (0 = no data)
  neighbor_count: number;
  x?: number;
  y?: number;
  fx?: number | null;
  fy?: number | null;
  latitude?: number;  // 新增
  longitude?: number; // 新增
  altitude?: number; // 新增
}

export interface TopoLink {
  source: string | TopoNode;
  target: string | TopoNode;
  tq: number;
  throughput: number;
}
