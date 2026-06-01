import { Component, OnInit, OnDestroy } from '@angular/core';
import { CommonModule } from '@angular/common';
import { Subscription, interval } from 'rxjs';
import { DroneStateService } from '../../services/drone-state.service';
import { DroneState, FleetState } from '../../models/drone.model';
import { TopologyDeckComponent } from '../topology/topology-deck/topology-deck.component';

export type DroneStatus = 'online' | 'degraded' | 'critical' | 'offline';
export type FilterType = 'all' | 'online' | 'degraded' | 'offline' | 'alarms';

export interface FeedEvent {
  id: string;
  time: string;
  message: string;
  severity: 'critical' | 'warning' | 'info';
}

@Component({
  selector: 'app-dashboard',
  standalone: true,
  imports: [CommonModule, TopologyDeckComponent],
  templateUrl: './dashboard.component.html',
  styleUrl: './dashboard.component.css',
})
export class DashboardComponent implements OnInit, OnDestroy {
  fleet: FleetState = { timestamp: 0, drone_count: 0, drones: {} };
  drones: DroneState[] = [];
  onlineCount = 0;
  offlineCount = 0;
  degradedCount = 0;
  criticalCount = 0;
  alarmCount = 0;
  isCollapsed: boolean = false;
  panelPosition: 'right' | 'bottom' = 'right'; 

  activeFilter: FilterType = 'all';
  selectedIp: string | null = null;

  eventFeed: FeedEvent[] = [];
  missionTime = '—';
  avgRssi = '—';
  totalLinks = 0;
  bestTq = 0;
  fleetHealth = 100;

  private missionStartEpoch = 0;
  private prevStatusMap = new Map<string, DroneStatus>();
  private initialized = false;
  private fleetSub!: Subscription;
  private alarmSub!: Subscription;
  private clockSub!: Subscription;

  constructor(private droneState: DroneStateService) {}

  ngOnInit(): void {
    this.fleetSub = this.droneState.fleet$.subscribe((f) => this.updateState(f));
    this.alarmSub = this.droneState.alarms$.subscribe(
      (alarms) => (this.alarmCount = alarms.filter((a) => !a.acknowledged).length)
    );
    this.clockSub = interval(1000).subscribe(() => this.updateMissionTime());
  }

  ngOnDestroy(): void {
    this.fleetSub?.unsubscribe();
    this.alarmSub?.unsubscribe();
    this.clockSub?.unsubscribe();
  }

  private updateState(f: FleetState): void {
    this.fleet = f;
    this.drones = Object.values(f.drones).sort((a, b) =>
      a.drone_ip.localeCompare(b.drone_ip)
    );

    let online = 0, degraded = 0, critical = 0, offline = 0;

    for (const drone of this.drones) {
      const status = this.getDroneStatus(drone);
      const prev = this.prevStatusMap.get(drone.drone_ip);

      if (this.initialized) {
        if (prev === undefined) {
          this.addEvent(drone.drone_ip, status, null);
        } else if (prev !== status) {
          this.addEvent(drone.drone_ip, status, prev);
        }
      }
      this.prevStatusMap.set(drone.drone_ip, status);

      if (status === 'online') online++;
      else if (status === 'degraded') degraded++;
      else if (status === 'critical') critical++;
      else offline++;
    }

    // Detect drones removed from fleet
    if (this.initialized) {
      for (const ip of this.prevStatusMap.keys()) {
        if (!f.drones[ip]) {
          this.addEvent(ip, 'offline', this.prevStatusMap.get(ip)!);
          this.prevStatusMap.delete(ip);
        }
      }
    }

    this.onlineCount = online;
    this.degradedCount = degraded;
    this.criticalCount = critical;
    this.offlineCount = offline;

    if (!this.initialized && this.drones.length > 0) {
      this.initialized = true;
      this.missionStartEpoch = Date.now() / 1000;
    }

    this.updateMetrics();
    this.updateMissionTime();
  }

  private addEvent(ip: string, newStatus: DroneStatus, prevStatus: DroneStatus | null): void {
    const msgMap: Record<string, string> = {
      'null->online':       `${ip} joined — ONLINE`,
      'null->degraded':     `${ip} joined — DEGRADED`,
      'null->critical':     `${ip} joined — CRITICAL`,
      'null->offline':      `${ip} joined — OFFLINE`,
      'online->degraded':   `${ip} signal degraded`,
      'online->critical':   `${ip} signal CRITICAL`,
      'online->offline':    `${ip} went OFFLINE`,
      'degraded->online':   `${ip} signal restored`,
      'degraded->critical': `${ip} signal CRITICAL`,
      'degraded->offline':  `${ip} went OFFLINE`,
      'critical->online':   `${ip} signal recovered`,
      'critical->degraded': `${ip} signal degraded`,
      'critical->offline':  `${ip} went OFFLINE`,
      'offline->online':    `${ip} back ONLINE`,
      'offline->degraded':  `${ip} reconnected — DEGRADED`,
      'offline->critical':  `${ip} reconnected — CRITICAL`,
    };

    const key = `${prevStatus ?? 'null'}->${newStatus}`;
    const message = msgMap[key] ?? `${ip}: ${prevStatus ?? 'NEW'} → ${newStatus}`;
    const severity: FeedEvent['severity'] =
      newStatus === 'offline' || newStatus === 'critical' ? 'critical' :
      newStatus === 'degraded' ? 'warning' : 'info';

    const time = new Date().toTimeString().slice(0, 8);
    this.eventFeed = [
      { id: `${ip}-${Date.now()}`, time, message, severity },
      ...this.eventFeed,
    ].slice(0, 60);
  }

  private updateMetrics(): void {
    const topo = this.droneState.getTopology();
    this.totalLinks = topo.links.length;

    const rssiSamples: number[] = [];
    let maxTq = 0;

    for (const drone of this.drones) {
      if (!drone.online) continue;
      const rssi = this.getAvgRssi(drone);
      if (rssi !== null) rssiSamples.push(rssi);
      for (const o of drone.originators) {
        if (o.best && o.tq > maxTq) maxTq = o.tq;
      }
    }

    this.bestTq = maxTq;
    this.avgRssi =
      rssiSamples.length > 0
        ? `${Math.round(rssiSamples.reduce((a, b) => a + b, 0) / rssiSamples.length)} dBm`
        : '—';

    const total = this.drones.length;
    if (total === 0) {
      this.fleetHealth = 100;
    } else {
      const score =
        this.onlineCount * 1.0 +
        this.degradedCount * 0.7 +
        this.criticalCount * 0.3;
      this.fleetHealth = Math.round((score / total) * 100);
    }
  }

  private updateMissionTime(): void {
    if (this.missionStartEpoch === 0) { this.missionTime = '—'; return; }
    const s = Math.round(Date.now() / 1000 - this.missionStartEpoch);
    const h = Math.floor(s / 3600);
    const m = Math.floor((s % 3600) / 60);
    const sec = s % 60;
    this.missionTime = `${String(h).padStart(2, '0')}:${String(m).padStart(2, '0')}:${String(sec).padStart(2, '0')}`;
  }

  getDroneStatus(drone: DroneState): DroneStatus {
    if (!drone.online) return 'offline';
    const rssi = this.getAvgRssi(drone);
    const tq = drone.originators.find((o) => o.best)?.tq ?? 255;
    if ((rssi !== null && rssi < -90) || tq < 50) return 'critical';
    if ((rssi !== null && rssi < -80) || tq < 100) return 'degraded';
    return 'online';
  }

  getAvgRssi(drone: DroneState): number | null {
    const samples = (drone.wifi_stats ?? [])
      .map((w) => w.signal_dbm)
      .filter((v) => v < 0);
    return samples.length > 0
      ? Math.round(samples.reduce((a, b) => a + b, 0) / samples.length)
      : null;
  }

  getTimeSince(epoch: number): string {
    const s = Math.round(Date.now() / 1000 - epoch);
    if (s < 5) return 'just now';
    if (s < 60) return `${s}s ago`;
    if (s < 3600) return `${Math.floor(s / 60)}m ago`;
    return `${Math.floor(s / 3600)}h ago`;
  }

  getHealthClass(): string {
    if (this.fleetHealth >= 90) return 'good';
    if (this.fleetHealth >= 70) return 'medium';
    return 'bad';
  }

  setFilter(f: FilterType): void {
    this.activeFilter = f;
  }

  isVisible(drone: DroneState): boolean {
    if (this.activeFilter === 'all') return true;
    if (this.activeFilter === 'alarms') {
      return (
        !drone.originators_ok ||
        !drone.neighbors_ok ||
        !drone.trans_global_ok ||
        !drone.trans_local_ok
      );
    }
    if (this.activeFilter === 'degraded') {
      const s = this.getDroneStatus(drone);
      return s === 'degraded' || s === 'critical';
    }
    return this.getDroneStatus(drone) === (this.activeFilter as DroneStatus);
  }

  selectDrone(drone: DroneState): void {
    this.selectedIp = this.selectedIp === drone.drone_ip ? null : drone.drone_ip;
  }

  get attentionDrones(): DroneState[] {
    return this.drones.filter((d) => {
      const s = this.getDroneStatus(d);
      return s === 'degraded' || s === 'critical' || s === 'offline';
    });
  }

  get alarmsNodeCount(): number {
    return this.drones.filter(
      (d) =>
        !d.originators_ok ||
        !d.neighbors_ok ||
        !d.trans_global_ok ||
        !d.trans_local_ok
    ).length;
  }

  getFilterCount(f: FilterType): number {
    if (f === 'all') return this.drones.length;
    if (f === 'online') return this.onlineCount;
    if (f === 'degraded') return this.degradedCount + this.criticalCount;
    if (f === 'offline') return this.offlineCount;
    return this.alarmsNodeCount;
  }

  toggleCollapse(): void {
    this.isCollapsed = !this.isCollapsed;
  }

  // 切換位置
  togglePosition() {
    this.panelPosition = this.panelPosition === 'right' ? 'bottom' : 'right';
  }
}
