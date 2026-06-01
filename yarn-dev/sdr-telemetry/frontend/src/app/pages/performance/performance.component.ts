import {
  Component, OnInit, OnDestroy, ElementRef, ViewChild, AfterViewInit,
} from '@angular/core';
import { CommonModule } from '@angular/common';
import { Subscription, interval } from 'rxjs';
import * as d3 from 'd3';

import { DroneStateService } from '../../services/drone-state.service';

interface TrafficSample {
  time: Date;
  tx_bps: number;
  rx_bps: number;
}

@Component({
  selector: 'app-performance',
  standalone: true,
  imports: [CommonModule],
  templateUrl: './performance.component.html',
  styleUrl: './performance.component.css',
})
export class PerformanceComponent implements OnInit, OnDestroy, AfterViewInit {
  @ViewChild('chartSvg') svgRef!: ElementRef<SVGSVGElement>;
  @ViewChild('chartContainer') containerRef!: ElementRef<HTMLDivElement>;

  droneCount = 0;
  totalTx = 0;
  totalRx = 0;
  totalTxPps = 0;
  totalRxPps = 0;
  totalDrops = 0;

  tableRows: {
    ip: string; online: boolean;
    tx_bps: number; rx_bps: number;
    tx_pps: number; rx_pps: number;
    tx_drop: number; rx_drop: number;
    total_tx: number; total_rx: number;
  }[] = [];

  private subs: Subscription[] = [];
  private history: TrafficSample[] = [];
  private maxHistory = 60;
  private chartInited = false;
  private lastTx = -1;
  private lastRx = -1;
  private lastDrops = -1;

  public selectedRow: any | null = null;
  private selectedHistory: TrafficSample[] = [];

  constructor(private droneState: DroneStateService) {}

  ngOnInit(): void {
    this.subs.push(

      this.droneState.fleet$.subscribe((f) => {
        this.droneCount = f.drone_count;
        this.aggregate(f);
      })
    );
    this.subs.push(interval(2000).subscribe(() => this.drawChart()));
  }

  ngAfterViewInit(): void {
    this.chartInited = true;
  }

  ngOnDestroy(): void {
    this.subs.forEach((s) => s.unsubscribe());
  }


  private aggregate(fleet: any): void {
    let tx = 0, rx = 0, txPps = 0, rxPps = 0, drops = 0;

    this.tableRows = Object.values(fleet.drones as Record<string, any>)
      .sort((a: any, b: any) => a.drone_ip.localeCompare(b.drone_ip))
      .map((d: any) => {
        const r = d.net_rates;
        if (!r) {
          return {
            ip: d.drone_ip,
            online: d.online,
            tx_bps: 0,
            rx_bps: 0,
            tx_pps: 0,
            rx_pps: 0,
            tx_drop: 0,
            rx_drop: 0,
            total_tx: d.net_stats?.tx_bytes ?? 0,
            total_rx: d.net_stats?.rx_bytes ?? 0,
          };
        }
        tx    += r.tx_bps;
        rx    += r.rx_bps;
        txPps += r.tx_pps;
        rxPps += r.rx_pps;
        drops += r.tx_drop_rate + r.rx_drop_rate;
        if(d.drone_ip == this.selectedRow){
          this.selectedHistory.push({ time: new Date(), tx_bps: r.tx_bps, rx_bps: r.rx_bps });
        }
        return {
          ip: d.drone_ip,
          online: d.online,
          tx_bps: r.tx_bps,
          rx_bps: r.rx_bps,
          tx_pps: r.tx_pps,
          rx_pps: r.rx_pps,
          tx_drop: r.tx_drop_rate,
          rx_drop: r.rx_drop_rate,
          total_tx: d.net_stats?.tx_bytes ?? 0,
          total_rx: d.net_stats?.rx_bytes ?? 0,
        };
      });

    this.totalTx = tx;
    this.totalRx = rx;
    this.totalTxPps = txPps;
    this.totalRxPps = rxPps;
    this.totalDrops = drops;

    if (tx !== this.lastTx || rx !== this.lastRx || drops !== this.lastDrops) {
      this.lastTx = tx;
      this.lastRx = rx;
      this.lastDrops = drops;
      this.history.push({ time: new Date(), tx_bps: tx, rx_bps: rx });
      if (this.history.length > this.maxHistory) {
        this.history.shift();
      }
    }
    if (this.selectedHistory.length > this.maxHistory) {
      this.selectedHistory.shift();
    }
  }


  drawChart(): void {
    if (!this.chartInited || !this.svgRef || this.history.length < 2) return;
    const currentData = (this.selectedRow && this.selectedHistory) 
    ? this.selectedHistory 
    : this.history;

    const container = this.containerRef.nativeElement;
    const width = container.clientWidth;
    const height = container.clientHeight;
    const margin = { top: 20, right: 20, bottom: 30, left: 60 };
    const innerW = width - margin.left - margin.right;
    const innerH = height - margin.top - margin.bottom;

    const svg = d3.select(this.svgRef.nativeElement);
    svg.selectAll('*').remove();
    svg.attr('width', width).attr('height', height);

    const g = svg.append('g').attr('transform', `translate(${margin.left},${margin.top})`);

    const x = d3.scaleTime()
      .domain(d3.extent(currentData, (d) => d.time) as [Date, Date])
      .range([0, innerW]);

    const maxY = Math.max(
      d3.max(currentData, (d) => Math.max(d.tx_bps, d.rx_bps)) ?? 1000,
      1000
    );

    const y = d3.scaleLinear()
      .domain([0, maxY * 1.1])
      .range([innerH, 0]);

    // Grid lines
    g.append('g')
      .attr('class', 'grid')
      .call(d3.axisLeft(y).ticks(5).tickSize(-innerW).tickFormat(() => ''))
      .selectAll('line').attr('stroke', 'var(--border-subtle)').attr('stroke-opacity', 0.5);
    g.selectAll('.grid .domain').remove();

    // X axis
    g.append('g')
      .attr('transform', `translate(0,${innerH})`)
      .call(d3.axisBottom(x).ticks(6).tickFormat(d3.timeFormat('%H:%M:%S') as any))
      .selectAll('text').attr('fill', 'var(--text-muted)').attr('font-size', '10px');
    g.selectAll('.domain').attr('stroke', 'var(--border-color)');
    g.selectAll('.tick line').attr('stroke', 'var(--border-color)');

    // Y axis
    g.append('g')
      .call(d3.axisLeft(y).ticks(5).tickFormat((d) => this.formatRate(d as number)))
      .selectAll('text').attr('fill', 'var(--text-muted)').attr('font-size', '10px');

    // TX area + line
    const txArea = d3.area<TrafficSample>()
      .x((d) => x(d.time))
      .y0(innerH)
      .y1((d) => y(d.tx_bps))
      .curve(d3.curveMonotoneX);

    g.append('path')
      .datum(currentData)
      .attr('fill', 'rgba(88, 166, 255, 0.1)')
      .attr('d', txArea);

    const txLine = d3.line<TrafficSample>()
      .x((d) => x(d.time))
      .y((d) => y(d.tx_bps))
      .curve(d3.curveMonotoneX);

    g.append('path')
      .datum(currentData)
      .attr('fill', 'none')
      .attr('stroke', 'var(--accent)')
      .attr('stroke-width', 2)
      .attr('d', txLine);

    // RX area + line
    const rxArea = d3.area<TrafficSample>()
      .x((d) => x(d.time))
      .y0(innerH)
      .y1((d) => y(d.rx_bps))
      .curve(d3.curveMonotoneX);

    g.append('path')
      .datum(currentData)
      .attr('fill', 'rgba(63, 185, 80, 0.1)')
      .attr('d', rxArea);

    const rxLine = d3.line<TrafficSample>()
      .x((d) => x(d.time))
      .y((d) => y(d.rx_bps))
      .curve(d3.curveMonotoneX);

    g.append('path')
      .datum(currentData)
      .attr('fill', 'none')
      .attr('stroke', 'var(--success)')
      .attr('stroke-width', 2)
      .attr('d', rxLine);

    // 1. currentData 的結構中有 time 屬性
    const bisectDate = d3.bisector((d: any) => d.time).left;

    // 2. 建立互動元件群組
    const focus = g.append('g').style('display', 'none');

    // 垂直掃描線
    const hoverLine = focus.append('line')
      .attr('class', 'hover-line')
      .attr('y1', 0)
      .attr('y2', innerH)
      .attr('stroke', 'var(--text-muted)')
      .attr('stroke-width', 1)
      .attr('stroke-dasharray', '3,3');

    // v1 的圓點與文字
    const dot1 = focus.append('circle').attr('r', 4).attr('fill', 'rgba(88, 166, 255, 0.5)');
    const text1 = focus.append('text').attr('fill', 'var(--text-muted)').attr('x', 10).attr('font-size', '12px');

    // v2 的圓點與文字
    const dot2 = focus.append('circle').attr('r', 4).attr('fill', 'rgba(63, 185, 80, 0.5)');
    const text2 = focus.append('text').attr('fill', 'var(--text-muted)').attr('x', 10).attr('font-size', '12px');

    // 3. 透明互動層
    g.append('rect')
      .attr('width', innerW)
      .attr('height', innerH)
      .style('fill', 'none')
      .style('pointer-events', 'all')
      .on('mouseover', () => focus.style('display', null))
      .on('mouseout', () => focus.style('display', 'none'))
      .on('mousemove', (event) => {
        // 找出最接近的數據點 d
        const x0 = x.invert(d3.pointer(event)[0]);
        const i = bisectDate(currentData, x0, 1);
        const d0 = currentData[i - 1];
        const d1 = currentData[i];
        if (!d0 || !d1) return;
        const d = (x0.getTime() - d0.time.getTime() > d1.time.getTime() - x0.getTime()) ? d1 : d0;

        const posX = x(d.time);
        const posY1 = y(d.tx_bps);
        const posY2 = y(d.rx_bps);

        // Determine vertical offsets for text labels to avoid overlap
        let offsetY1 = -10; // Default offset for TX label
        let offsetY2 = -10; // Default offset for RX label

        // If the Y positions are too close, stagger the labels
        if (Math.abs(posY1 - posY2) < 20) { // Assuming 20px is enough space
          if (posY1 < posY2) { // TX is above RX, so put TX label above and RX label below
            offsetY2 = 10;
          } else { // RX is above TX, so put RX label above and TX label below
            offsetY1 = 10;
          }
        }

        // 更新垂直線
        hoverLine.attr('transform', `translate(${posX}, 0)`);

        // 更新 v1 標記
        dot1.attr('transform', `translate(${posX}, ${posY1})`);
        text1.attr('transform', `translate(${posX}, ${posY1 + offsetY1})`)
            .text(`TX: ${this.formatRate(d.tx_bps)}`);

        // 更新 v2 標記
        dot2.attr('transform', `translate(${posX}, ${posY2})`);
        text2.attr('transform', `translate(${posX}, ${posY2 + offsetY2})`)
            .text(`RX: ${this.formatRate(d.rx_bps)}`);
    });
  
    // Legend
    const legend = g.append('g').attr('transform', `translate(${innerW - 120}, 0)`);
    legend.append('line').attr('x1', 0).attr('x2', 16).attr('y1', 6).attr('y2', 6)
      .attr('stroke', 'var(--accent)').attr('stroke-width', 2);
    legend.append('text').attr('x', 22).attr('y', 10).attr('fill', 'var(--text-muted)')
      .attr('font-size', '11px').text('TX');

    legend.append('line').attr('x1', 50).attr('x2', 66).attr('y1', 6).attr('y2', 6)
      .attr('stroke', 'var(--success)').attr('stroke-width', 2);
    legend.append('text').attr('x', 72).attr('y', 10).attr('fill', 'var(--text-muted)')
      .attr('font-size', '11px').text('RX');
  }

  formatRate(bps: number): string {
    if (bps >= 1_000_000) return (bps / 1_000_000).toFixed(1) + ' Mbps';
    if (bps >= 1_000) return (bps / 1_000).toFixed(1) + ' Kbps';
    return bps.toFixed(0) + ' bps';
  }

  formatPps(pps: number): string {
    if (pps >= 1_000) return (pps / 1_000).toFixed(1) + 'K/s';
    return pps.toFixed(0) + '/s';
  }

  formatBytes(bytes: number): string {
    if (bytes >= 1_073_741_824) return (bytes / 1_073_741_824).toFixed(1) + ' GB';
    if (bytes >= 1_048_576) return (bytes / 1_048_576).toFixed(1) + ' MB';
    if (bytes >= 1_024) return (bytes / 1_024).toFixed(1) + ' KB';
    return bytes + ' B';
  }

  // 點擊 Row 的處理函式
  onRowClick(row: any): void {
    this.selectedHistory.length = 0;
    if (this.selectedRow === row.ip) {
      // 如果點擊「已經選中」的行 -> 取消選擇，回復總和
      this.selectedRow = null;
    } else {
      // 點擊新行 -> 切換為該行的資料
      this.selectedRow = row.ip;
    }
    
    // 重新繪製 D3 圖表
    this.drawChart();
  }
}
