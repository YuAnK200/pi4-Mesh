import { Injectable } from '@angular/core';
import { BehaviorSubject, Observable } from 'rxjs';

import { map } from 'rxjs/operators';
import { FleetState, DroneState, Alarm, TopoNode, TopoLink } from '../models/drone.model';
import { WebSocketService } from './websocket.service';

@Injectable({ providedIn: 'root' })
export class DroneStateService {
  private fleetState = new BehaviorSubject<FleetState>({
    timestamp: 0,
    drone_count: 0,
    drones: {},
  });
  private alarms = new BehaviorSubject<Alarm[]>([]);


  fleet$: Observable<FleetState> = this.fleetState.asObservable();
  drones$: Observable<DroneState[]> = this.fleet$.pipe(
    map((f) => Object.values(f.drones))
  );
  droneCount$: Observable<number> = this.fleet$.pipe(map((f) => f.drone_count));
  alarms$: Observable<Alarm[]> = this.alarms.asObservable();


  constructor(private wsSvc: WebSocketService) {
    this.wsSvc.state$.subscribe((state) => {
      this.fleetState.next(state);
      this.checkAlarms(state);

    });
  }

  getDrone(ip: string): DroneState | undefined {
    return this.fleetState.value.drones[ip];
  }

  /** Build D3 topology from current state */
  getTopology(): { nodes: TopoNode[]; links: TopoLink[] } {
    const fleet = this.fleetState.value;
    const nodes: TopoNode[] = [];
    const links: TopoLink[] = [];
    const linkSet = new Set<string>();

    // Step 1: Derive MAC → IP map.
    // Each drone's own MAC does NOT appear in its own originator list, but DOES
    // appear in other fleet drones' originator lists. A count threshold of ≥ 2
    // filters out non-fleet MACs (e.g. intermediate vxlan nodes that only appear
    // in one drone's originator table).
    const macOccurrences = new Map<string, number>();
    for (const [, drone] of Object.entries(fleet.drones)) {
      for (const mac of new Set(drone.originators.map((o) => o.orig_address))) {
        macOccurrences.set(mac, (macOccurrences.get(mac) ?? 0) + 1);
      }
    }

    const ipToMac = new Map<string, string>();
    const macToIp = new Map<string, string>();
    for (const [ip, drone] of Object.entries(fleet.drones)) {
      const ownOrigMacs = new Set(drone.originators.map((o) => o.orig_address));
      for (const [mac, count] of macOccurrences.entries()) {
        if (!ownOrigMacs.has(mac) && count >= 2) {
          ipToMac.set(ip, mac);
          macToIp.set(mac, ip);
          break;
        }
      }
    }

    // Step 2: Build per-drone originator TQ lookup (best route to each MAC).
    const origTqByIp = new Map<string, Map<string, number>>();
    for (const [ip, drone] of Object.entries(fleet.drones)) {
      const tqMap = new Map<string, number>();
      for (const o of drone.originators) {
        if (o.best) tqMap.set(o.orig_address, o.tq);
      }
      origTqByIp.set(ip, tqMap);
    }

    // Step 3: Build nodes.
    for (const [ip, drone] of Object.entries(fleet.drones)) {
      const tqs = drone.originators.filter((o) => o.best).map((o) => o.tq);
      const avgTq = tqs.length > 0
        ? Math.round(tqs.reduce((a, b) => a + b, 0) / tqs.length)
        : 0;

      // Average RSSI from wifi_stats (signal_dbm values are negative; 0 means no data)
      const rssiSamples = (drone.wifi_stats ?? [])
        .map((w: any) => w.signal_dbm as number)
        .filter((v: number) => v < 0);
      const rssi = rssiSamples.length > 0
        ? Math.round(rssiSamples.reduce((a: number, b: number) => a + b, 0) / rssiSamples.length)
        : 0;

      nodes.push({
        id: ip,
        label: drone.drone_id || ip.split('.').pop()!,
        online: drone.online,
        tq_avg: avgTq,
        rssi,
        neighbor_count: drone.neighbors.length,
        latitude: drone.gps?.latitude,
        longitude: drone.gps?.longitude,
        altitude: drone.gps?.altitude,
      });
    }

    // Step 4: Build links using neighbors (direct physical connections only).
    // TQ is cross-referenced from both sides' originator tables and averaged.
    for (const [ipA, droneA] of Object.entries(fleet.drones)) {
      for (const neighbor of droneA.neighbors) {
        const ipB = macToIp.get(neighbor.neigh_address);
        if (!ipB || ipB === ipA) continue;

        const linkKey = [ipA, ipB].sort().join('-');
        if (linkSet.has(linkKey)) continue;
        linkSet.add(linkKey);

        const macB = ipToMac.get(ipB) ?? '';
        const macA = ipToMac.get(ipA) ?? '';
        const tqAtoB = origTqByIp.get(ipA)?.get(macB) ?? 0;
        const tqBtoA = origTqByIp.get(ipB)?.get(macA) ?? 0;
        const tq = tqAtoB > 0 && tqBtoA > 0
          ? Math.round((tqAtoB + tqBtoA) / 2)
          : tqAtoB || tqBtoA;

        links.push({
          source: ipA,
          target: ipB,
          tq,
          throughput: neighbor.throughput,
        });
      }
    }

    return { nodes, links };
  }

  acknowledgeAlarm(id: string): void {
    const current = this.alarms.value;
    this.alarms.next(
      current.map((a) => (a.id === id ? { ...a, acknowledged: true } : a))
    );
  }

  private checkAlarms(state: FleetState): void {
    const current = this.alarms.value;
    const now = Date.now() / 1000;

    for (const [ip, drone] of Object.entries(state.drones)) {
      // Offline alarm
      if (!drone.online) {
        const exists = current.find(
          (a) => a.source_ip === ip && a.message.includes('offline') && !a.acknowledged
        );
        if (!exists) {
          current.push({
            id: `${ip}-offline-${Date.now()}`,
            timestamp: now,
            source_ip: ip,
            severity: 'critical',
            message: `Drone ${ip} is offline (last seen ${Math.round(now - drone.last_seen)}s ago)`,
            acknowledged: false,
          });
        }
      }

      // Low TQ alarm
      const bestOrig = drone.originators.filter((o) => o.best);
      for (const orig of bestOrig) {
        if (orig.tq < 100) {
          const exists = current.find(
            (a) =>
              a.source_ip === ip &&
              a.message.includes('Low TQ') &&
              !a.acknowledged &&
              now - a.timestamp < 30
          );
          if (!exists) {
            current.push({
              id: `${ip}-lowtq-${Date.now()}`,
              timestamp: now,
              source_ip: ip,
              severity: 'warning',
              message: `Low TQ (${orig.tq}/255) to ${orig.orig_address}`,
              acknowledged: false,
            });
          }
        }
      }
    }

    // Keep only last 100 alarms
    this.alarms.next(current.slice(-100));
  }

}
