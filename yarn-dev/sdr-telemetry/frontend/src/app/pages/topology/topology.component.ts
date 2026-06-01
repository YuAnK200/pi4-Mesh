import {
  Component, OnDestroy, ElementRef, ViewChild, AfterViewInit,
  OnChanges,
  SimpleChanges,
  Input,
  NgZone,
} from '@angular/core';
import { CommonModule } from '@angular/common';
import { Subscription, timer } from 'rxjs';
import * as d3 from 'd3';
import { DroneStateService } from '../../services/drone-state.service';
import { TopoNode, TopoLink } from '../../models/drone.model';

// Zoom level at which GPS dots + leader lines become visible
const GPS_DOT_ZOOM_THRESHOLD = 2;

// Node radius (screen pixels, stays constant regardless of zoom)
const NODE_R = 20;

@Component({
  selector: 'app-topology',
  standalone: true,
  imports: [CommonModule],
  templateUrl: './topology.component.html',
  styleUrl: './topology.component.css',
})
export class TopologyComponent implements OnChanges, OnDestroy, AfterViewInit {
  @ViewChild('graphSvg') svgRef!: ElementRef<SVGSVGElement>;
  @ViewChild('graphContainer') containerRef!: ElementRef<HTMLDivElement>;

  nodeCount = 0;
  linkCount = 0;

  private sub!: Subscription;
  private simulation: d3.Simulation<TopoNode, TopoLink> | null = null;
  private svg: d3.Selection<SVGSVGElement, unknown, null, undefined> | null = null;
  private g: d3.Selection<SVGGElement, unknown, null, undefined> | null = null;
  private linkG!:      d3.Selection<SVGGElement, unknown, null, undefined>;
  private linkLabelG!: d3.Selection<SVGGElement, unknown, null, undefined>;
  private gpsDotG!:    d3.Selection<SVGGElement, unknown, null, undefined>;
  private gpsLinkG!:    d3.Selection<SVGGElement, unknown, null, undefined>;
  private nodeG!:      d3.Selection<SVGGElement, unknown, null, undefined>;
  private compassArrow!: d3.Selection<SVGGElement, unknown, null, undefined>;

  // Track topology structure to detect actual changes
  private prevNodeKey = '';
  private prevLinkKey = '';

  // Current zoom scale — used to keep node size constant on screen
  private currentK = 1;

  // GPS show/hide threshold
  private showGps = false;

  // 追蹤畫布大小與旋轉狀態
  private containerWidth = 0;
  private containerHeight = 0;
  private currentAngle = 0; // 記錄當前的旋轉角度 (度)

  // 記錄 Leader 節點在畫布上的投影座標歷史 [gx, gy]
  private leaderProjectedHistory: [number, number][] = [];
  private leaderVx = 0;
  private leaderVy = 0;

  isLeaderLocked: boolean = false;

  @Input() isActive: boolean = false; // 接收父層的顯示狀態
  
  constructor(private droneState: DroneStateService,
    private ngZone: NgZone,
  ) {}

  ngOnChanges(changes: SimpleChanges) {
    if (changes['isActive']) {
      this.toggleInterval(this.isActive);
    }
  }
  private toggleInterval(shouldRun: boolean) {
    // 先取消舊的，避免重複建立
    if (this.sub) { this.sub.unsubscribe(); }

    if (shouldRun) {
      // 顯示時，在 Angular 區域外啟動計時器以確保高效能
      this.ngZone.runOutsideAngular(() => {
        this.sub = timer(0, 2000).subscribe(() => this.updateGraph());
      });
    } else {
      console.log('子組件已隱藏，Interval 已完全釋放');
    }
  }

  ngAfterViewInit(): void {
    this.initGraph();
    this.updateGraph();
  }

  ngOnDestroy(): void {
    this.sub?.unsubscribe();
    this.simulation?.stop();
  }

  private initGraph(): void {
    const container = this.containerRef.nativeElement;
    this.containerWidth  = container.clientWidth;
    this.containerHeight = container.clientHeight;

    this.svg = d3.select(this.svgRef.nativeElement)
      .attr('width', this.containerWidth)
      .attr('height', this.containerHeight);

    // ── Zoom ──────────────────────────────────────────────────────────────
    const zoom = d3.zoom<SVGSVGElement, unknown>()
      .scaleExtent([0.3, 20])
      .on('zoom', (event) => this.onZoom(event));
    this.svg.call(zoom);

    this.g = this.svg.append('g');

    // ── Layer order: links → link-labels → GPS dots → leaders → nodes ───
    this.linkG      = this.g.append('g').attr('class', 'links');
    this.linkLabelG = this.g.append('g').attr('class', 'link-labels');
    this.gpsDotG    = this.g.append('g').attr('class', 'gps-dots');
    this.gpsLinkG   = this.g.append('g').attr('class', 'gps-links');
    this.nodeG      = this.g.append('g').attr('class', 'nodes');

    this.initCompass();

    // ── Force simulation ──────────────────────────────────────────────────
    // forceX/Y pull each node toward its projected GPS coordinate (gx, gy).
    // forceCollide pushes overlapping nodes apart.
    // fx/fy are NEVER set — nodes are free to move so collide can work.
    this.simulation = d3.forceSimulation<TopoNode>()
      .force('link',      d3.forceLink<TopoNode, TopoLink>([]).id((d) => d.id).distance(120))
      .force('charge',    d3.forceManyBody().strength(-200))
      .force('gpsX',      d3.forceX<TopoNode>((d) => (d as any).gx ?? 0).strength(0.12))
      .force('gpsY',      d3.forceY<TopoNode>((d) => (d as any).gy ?? 0).strength(0.12))
      .force('collision', d3.forceCollide<TopoNode>().radius(NODE_R + 8).strength(0.9))
      .on('tick', () => this.onTick());
  }

  updateCompass(width: number): void {
    // 在 updateGraph() 裡面的 const width = container.clientWidth; 下方：
    const R   = 18; 
    const PAD = 16;
    const cx  = width - R - PAD;
    const cy  = R + PAD;

    // 動態修正指北針在 SVG 上的右上角位置
    this.svg!.select('.compass').attr('transform', `translate(${cx},${cy})`);
  }

  initCompass(): void {
    const R   = 18;   // outer radius 
    const PAD = 16;   // margin from SVG edge
    const cx  = this.containerWidth  - R - PAD;
    const cy  = R + PAD;

    const compassG = this.svg!
      .append('g')
      .attr('class', 'compass')
      .attr('transform', `translate(${cx},${cy})`);
    
    compassG.append('circle')
      .attr('r', R + 4)
      .attr('fill', 'var(--surface-base)')
      .attr('fill-opacity', 0.75)
      .attr('stroke', 'var(--border-color)')
      .attr('stroke-width', 1);

    this.compassArrow= compassG.append('g').attr('class', 'compass-arrow');

    // North needle
    this.compassArrow.append('path')
      .attr('class', 'compass-needle-n')
      .attr('d', `M 0,0 L ${R * 0.22},${R * 0.35} L 0,${-R * 0.85} L ${-R * 0.22},${R * 0.35} Z`)
      .attr('fill', 'var(--text-secondary)')
      .attr('stroke', 'none');

    this.compassArrow.append('text')
    .attr('class', 'compass-label-n')
    .attr('y', -R * 0.88 - 6)
    .attr('text-anchor', 'middle')
    .attr('dominant-baseline', 'central')
    .attr('font-size', '9px')
    .attr('font-weight', '700')
    .attr('fill', 'var(--text-secondary)')
    .text('N');
  }

  // ── Zoom handler ─────────────────────────────────────────────────────────
  private onZoom(event: d3.D3ZoomEvent<SVGSVGElement, unknown>): void {
    this.currentK = event.transform.k;
    this.onTick();
  }

  // onTick，導入 Camera Tracking 矩陣運算
  private onTick(event?: any): void {
    if (!this.simulation) return;
    
    const nodes = this.simulation.nodes();
    // 定義 Leader 節點 ──
    const leaderNode = nodes.find((n) => (n as any).role === 'leader') ?? (nodes.length > 0 ? nodes[0] : null);
    // 透過 d3.zoomTransform 取得當前滑鼠在畫布上的實際拖動狀態
    const t = d3.zoomTransform(this.svgRef.nativeElement);
    
    if (this.isLeaderLocked && leaderNode) {
      const leaderX = leaderNode.x ?? 0;
      const leaderY = leaderNode.y ?? 0;

      const vx = this.leaderVx;
      const vy = this.leaderVy;
      
      // 避免分母為 0 或靜止不動時的角度抖動
      if (Math.hypot(vx, vy) > 0.1) {
        const headingRadians = Math.atan2(vy, vx);
        const headingDegrees = headingRadians * (180 / Math.PI);
        this.currentAngle = -headingDegrees; 
      }

      // 應用 Camera 變形矩陣 ──
      // 步驟：1. 移到畫面中心 -> 2. 旋轉地圖 -> 3. 縮放 -> 4. 將原本 Leader 的世界座標扣除(置中)
      const centerX = this.containerWidth / 2;
      const centerY = this.containerHeight / 4;
      // 計算滑鼠拖拽偏移量 (Mouse Offset) ──
      const mouseOffsetX = t.x - centerX;
      const mouseOffsetY = t.y - centerY;

      this.g!.attr('transform', `
        translate(${centerX + mouseOffsetX}, ${centerY + mouseOffsetY})        
        scale(${this.currentK})
        rotate(${this.currentAngle})
        translate(${-leaderX}, ${-leaderY})
      `);
    } else {
      this.currentAngle = 0; // 不旋轉
      // 如果是由力導向 tick 觸發，且沒開啟鎖定，就直接套用 D3 Zoom 當前的平移與縮放
      if (!event) {
        this.g!.attr('transform', t.toString());
      }
    }

    if (this.compassArrow) {
      this.compassArrow.attr('transform', `rotate(${this.currentAngle})`);
    }

    // 保持文字與圖示的「抗旋轉/抗縮放」(水平置正) ──
    // 為了不讓無人機的圖示和文字跟著地圖顛倒，我們在子元素上套用反向旋轉 (-currentAngle)
    const invK = 1 / this.currentK;
    const invAngle = -this.currentAngle;

    this.nodeG.selectAll<SVGGElement, TopoNode>('g').each(function(d) {
      const el = d3.select(this);
      // 更新節點位置 (在 D3 的世界座標系中)
      el.attr('transform', `translate(${d.x ?? 0},${d.y ?? 0}) rotate(${invAngle})`);

      // 保持你原本的 Constant Screen Size 邏輯
      el.select<SVGCircleElement>('.node-circle')
        .attr('r', NODE_R * invK)
        .attr('stroke-width', 2 * invK);
      el.select<SVGTextElement>('.node-inner')
        .attr('font-size', `${9 * invK}px`)
        .attr('dy', 4 * invK);
      el.select<SVGTextElement>('.node-label')
        .attr('font-size', `${11 * invK}px`)
        .attr('dy', 48 * invK);
      el.select<SVGRectElement>('.node-tq-bg')
        .attr('x',      -22 * invK)
        .attr('y',       22 * invK)
        .attr('width',   44 * invK)
        .attr('height',  14 * invK)
        .attr('rx',       3 * invK);
      el.select<SVGTextElement>('.node-tq-text')
        .attr('font-size', `${8 * invK}px`)
        .attr('dy', 32 * invK);
    });

    // ── E. 其餘線條與標籤的繪製 (維持原樣，但粗細隨 invK 縮放) ──
    this.linkG.selectAll<SVGLineElement, TopoLink>('line')
      .attr('x1', (d: any) => d.source.x)
      .attr('y1', (d: any) => d.source.y)
      .attr('x2', (d: any) => d.target.x)
      .attr('y2', (d: any) => d.target.y)
      .attr('stroke-width', 2 * invK);

    this.linkLabelG.selectAll<SVGTextElement, TopoLink>('text')
      .attr('x', (d: any) => (d.source.x + d.target.x) / 2)
      .attr('y', (d: any) => (d.source.y + d.target.y) / 2 - 6)
      .attr('font-size', `${9 * invK}px`)
      // 讓線條上的 TQ 文字也保持水平
      .attr('transform', (d: any) => {
        const x = (d.source.x + d.target.x) / 2;
        const y = (d.source.y + d.target.y) / 2 - 6;
        return `rotate(${invAngle}, ${x}, ${y})`;
      });

    // GPS dots
    this.gpsDotG.selectAll<SVGCircleElement, TopoNode>('circle')
      .attr('cx', (d) => (d as any).gx ?? d.x ?? 0)
      .attr('cy', (d) => (d as any).gy ?? d.y ?? 0)
      .attr('r', 3 * invK)
      .attr('opacity', this.currentK >= GPS_DOT_ZOOM_THRESHOLD ? 0.7 : 0);

    // gps links lines
    this.gpsLinkG.selectAll<SVGLineElement, TopoNode>('line')
      .attr('x1', (d) => (d as any).gx ?? d.x ?? 0)
      .attr('y1', (d) => (d as any).gy ?? d.y ?? 0)
      .attr('x2', (d) => d.x ?? 0)
      .attr('y2', (d) => d.y ?? 0)
      .attr('stroke-width', 0.5 * invK)
      .attr('opacity', this.currentK >= GPS_DOT_ZOOM_THRESHOLD ? 0.45 : 0);
  }

  // ── Update graph ──────────────────────────────────────────────────────────
  private updateGraph(): void {
    if (!this.simulation || !this.linkG) return;

    const topo = this.droneState.getTopology();
    this.nodeCount = topo.nodes.length;
    this.linkCount = topo.links.length;

    if (topo.nodes.length === 0) return;

    // Detect structural changes
    const nodeKey = topo.nodes
      .map((n) => `${n.id}:${n.latitude ?? 0}:${n.longitude ?? 0}`)
      .sort().join(',');
    const linkKey = topo.links
      .map((l) => `${l.source as string}>${l.target as string}`)
      .sort().join(',');
    const topoChanged = nodeKey !== this.prevNodeKey || linkKey !== this.prevLinkKey;

    if (topoChanged) {
      this.prevNodeKey = nodeKey;
      this.prevLinkKey = linkKey;

      const container = this.containerRef.nativeElement;
      const width  = container.clientWidth;
      const height = container.clientHeight;

      this.updateCompass(width);

      // ── GPS → canvas projection ─────────────────────────────────────────
      // Add padding so nodes near the edge aren't clipped.
      const PAD = NODE_R * 3;
      const geoNodes = topo.nodes.filter(
        (n) => n.latitude != null && n.longitude != null
      );

      const projection = geoNodes.length > 0
        ? d3.geoMercator().fitExtent(
            [[PAD, PAD], [width - PAD, height - PAD]],
            {
              type: 'FeatureCollection',
              features: geoNodes.map((n) => ({
                type: 'Feature' as const,
                properties: {},
                geometry: {
                  type: 'Point' as const,
                  coordinates: [n.longitude!, n.latitude!],
                },
              })),
            }
          )
        : null;

      // Snapshot current simulation positions for existing nodes
      const existingPos = new Map<string, { x: number; y: number }>();
      for (const n of this.simulation.nodes()) {
        existingPos.set(n.id, { x: n.x ?? 0, y: n.y ?? 0 });
      }

      // Assign gx/gy (GPS anchor) and seed x/y for new nodes
      for (const n of topo.nodes) {
        const pos = existingPos.get(n.id);

        if (n.latitude != null && n.longitude != null && projection) {
          const [px, py] = projection([n.longitude, n.latitude]) ?? [width / 2, height / 2];
          (n as any).gx = px;
          (n as any).gy = py;
          // Only set initial x/y if this node is new — preserve simulation position otherwise
          if (!pos) {
            n.x = px;
            n.y = py;
          } else {
            n.x = pos.x;
            n.y = pos.y;
          }
        } else {
          (n as any).gx = undefined;
          (n as any).gy = undefined;
          n.x = pos?.x ?? width / 2 + (Math.random() - 0.5) * 200;
          n.y = pos?.y ?? height / 2 + (Math.random() - 0.5) * 200;
        }

        // Never pin nodes — let forceX/Y + collide do the work
        n.fx = null;
        n.fy = null;
      }

      // ── 找到 Leader 節點並計算其移動向量 ─────────────────────────────────────
      const leaderNode = topo.nodes.find((n) => (n as any).role === 'leader') ?? (topo.nodes.length > 0 ? topo.nodes[0] : null);

      if (leaderNode && (leaderNode as any).gx !== undefined && (leaderNode as any).gy !== undefined) {
        const currentGx = (leaderNode as any).gx;
        const currentGy = (leaderNode as any).gy;

        // 記錄目前的投影座標
        this.leaderProjectedHistory.push([currentGx, currentGy]);
        if (this.leaderProjectedHistory.length > 3) {
          this.leaderProjectedHistory.shift();
        }

        // 根據歷史軌跡計算向量
        if (this.leaderProjectedHistory.length >= 2) {
          const first = this.leaderProjectedHistory[0];
          const last = this.leaderProjectedHistory[this.leaderProjectedHistory.length - 1];
          
          // 計算這段時間內的總位移量量
          this.leaderVx = last[0] - first[0];
          this.leaderVy = last[1] - first[1];
        } else {
          // 剛開局或只有一筆資料時，預設朝上 (vx=0, vy=1)
          this.leaderVx = 0;
          this.leaderVy = 1;
        }
      }

      // ── Feed simulation ──────────────────────────────────────────────────
      this.simulation.nodes(topo.nodes);
      (this.simulation.force('link') as d3.ForceLink<TopoNode, TopoLink>)
        .links(topo.links as any);

      // Update forceX/Y targets (in case nodes changed)
      (this.simulation.force('gpsX') as d3.ForceX<TopoNode>)
        .x((d) => (d as any).gx ?? (d.x ?? 0));
      (this.simulation.force('gpsY') as d3.ForceY<TopoNode>)
        .y((d) => (d as any).gy ?? (d.y ?? 0));

      // ── Links ────────────────────────────────────────────────────────────
      this.linkG.selectAll<SVGLineElement, TopoLink>('line')
        .data(topo.links)
        .join('line')
        .attr('stroke', (d) => this.linkColor(d.tq))
        .attr('stroke-width', 2 / this.currentK)
        .attr('stroke-opacity', 0.6);

      this.linkLabelG.selectAll<SVGTextElement, TopoLink>('text')
        .data(topo.links)
        .join('text')
        .attr('fill', 'var(--text-muted)')
        .attr('font-size', `${9 / this.currentK}px`)
        .attr('text-anchor', 'middle')
        .text((d) => d.tq > 0 ? `TQ:${d.tq}` : '');

      // ── GPS dots (one per node) ──────────────────────────────────────────
      this.gpsDotG.selectAll<SVGCircleElement, TopoNode>('circle')
        .data(topo.nodes, (d) => d.id)
        .join('circle')
        .attr('fill', 'var(--text-secondary, #888)')
        .attr('r', 3 / this.currentK)
        .attr('opacity', this.showGps ? 0.7 : 0);

      // ── gps links lines (one per node) ──────────────────────────────────────
      this.gpsLinkG.selectAll<SVGLineElement, TopoNode>('line')
        .data(topo.nodes, (d) => d.id)
        .join('line')
        .attr('stroke', 'var(--text-muted)')
        .attr('stroke-dasharray', '3 3')
        .attr('stroke-width', 0.5 / this.currentK)
        .attr('opacity', this.showGps ? 0.45 : 0)
        .attr('fill', 'none');

      // ── Big nodes ────────────────────────────────────────────────────────
      const nodeUpdate = this.nodeG
        .selectAll<SVGGElement, TopoNode>('g')
        .data(topo.nodes, (d) => d.id);

      const nodeEnter = nodeUpdate.enter().append('g');

      nodeEnter.append('circle')
        .attr('r', NODE_R / this.currentK)
        .attr('stroke-width', 2 / this.currentK)
        .attr('class', 'node-circle');

      nodeEnter.append('text')
        .attr('dy', 48 / this.currentK)
        .attr('text-anchor', 'middle')
        .attr('fill', 'var(--text-primary)')
        .attr('font-size', `${11 / this.currentK}px`)
        .attr('font-weight', '600')
        .attr('class', 'node-label');

      nodeEnter.append('text')
        .attr('dy', 4 / this.currentK)
        .attr('text-anchor', 'middle')
        .attr('fill', '#fff')
        .attr('font-size', `${9 / this.currentK}px`)
        .attr('font-weight', '700')
        .attr('class', 'node-inner');

      nodeEnter.append('rect')
        .attr('x',      -22 / this.currentK)
        .attr('y',       22 / this.currentK)
        .attr('width',   44 / this.currentK)
        .attr('height',  14 / this.currentK)
        .attr('rx',       3 / this.currentK)
        .attr('opacity', 0.9)
        .attr('class', 'node-tq-bg');

      nodeEnter.append('text')
        .attr('dy', 32 / this.currentK)
        .attr('text-anchor', 'middle')
        .attr('fill', '#fff')
        .attr('font-size', `${8 / this.currentK}px`)
        .attr('font-weight', '700')
        .attr('class', 'node-tq-text');

      nodeUpdate.exit().remove();

      // Update visuals for both new and existing nodes
      this.updateNodeVisuals(nodeEnter.merge(nodeUpdate as any));

      // Gentle restart — existing nodes start from current positions
      this.simulation.alpha(0.3).restart();
    } else {
      // Topology unchanged: mutate bound objects to preserve simulation positions
      const newNodeMap = new Map(topo.nodes.map((n) => [n.id, n]));
      this.nodeG.selectAll<SVGGElement, TopoNode>('g').each(function(d) {
        const updated = newNodeMap.get(d.id);
        if (updated) {
          d.online          = updated.online;
          d.tq_avg          = updated.tq_avg;
          d.rssi            = updated.rssi;
          d.label           = updated.label;
          d.neighbor_count  = updated.neighbor_count;
        }
      });
      this.updateNodeVisuals(this.nodeG.selectAll<SVGGElement, TopoNode>('g'));
    }
  }

  private updateNodeVisuals(
    sel: d3.Selection<SVGGElement, TopoNode, any, any>
  ): void {
    sel.select<SVGCircleElement>('.node-circle')
      .attr('fill',   (d) => d.online ? 'var(--accent)'       : 'var(--text-muted)')
      .attr('stroke', (d) => d.online ? 'var(--accent-light)'  : 'var(--border-color)');
    sel.select<SVGTextElement>('.node-label').text((d) => d.id);
    sel.select<SVGTextElement>('.node-inner').text((d) => d.label);
    sel.select<SVGRectElement>('.node-tq-bg')
      .attr('fill', (d) => d.rssi < 0 ? this.rssiBadgeColor(d.rssi) : 'transparent');
    sel.select<SVGTextElement>('.node-tq-text')
      .text((d) => d.rssi < 0 ? `${d.rssi}dBm` : '');
  }

  private linkColor(tq: number): string {
    if (tq >= 200) return 'var(--success)';
    if (tq >= 100) return 'var(--warning)';
    if (tq > 0)    return 'var(--danger)';
    return 'var(--text-muted)';
  }

  private rssiBadgeColor(rssi: number): string {
    if (rssi >= -65) return '#2ea043';   // Strong
    if (rssi >= -80) return '#9e6a03';   // Medium
    return '#da3633';                    // Weak
  }

  toggleLocked(): void {
    this.isLeaderLocked = !this.isLeaderLocked;
  
    // ── 情況 A：解除鎖定，自適應全螢幕並置中 ──────────────────────────────────
    if (!this.isLeaderLocked && this.simulation) {
      const nodes = this.simulation.nodes();
      
      if (nodes.length > 0) {
        let minX = Infinity, maxX = -Infinity;
        let minY = Infinity, maxY = -Infinity;
  
        nodes.forEach(n => {
          const nx = n.x ?? 0;
          const ny = n.y ?? 0;
          if (nx < minX) minX = nx;
          if (nx > maxX) maxX = nx;
          if (ny < minY) minY = ny;
          if (ny > maxY) maxY = ny;
        });
  
        const graphWidth = maxX - minX;
        const graphHeight = maxY - minY;
        const graphCenterX = minX + graphWidth / 2;
        const graphCenterY = minY + graphHeight / 2;

        // 自適應時，對齊的是畫面的正中心 (width / 2, height / 2)
        const nextX = this.containerWidth / 2 - graphCenterX * this.currentK;
        const nextY = this.containerHeight / 2 - graphCenterY * this.currentK;

        d3.select(this.svgRef.nativeElement)
          .transition()
          .duration(750) 
          .call(
            d3.zoom<SVGSVGElement, unknown>().transform, 
            d3.zoomIdentity.translate(nextX, nextY).scale(this.currentK)
          );
      }
    // ── 情況 B：重新開啟鎖定，強制將 D3 Zoom 狀態歸位到 (width/2, height/4) ──
    } else {
      // 關鍵修正：當要重新鎖定 Leader 時，我們必須將 D3 Zoom 的基準平移點
      // 重新設定回你當初在 initGraph 中定義的中心點 (centerX, centerY) 
      // 這樣 onTick() 內計算的 mouseOffsetX / Y 才會是正確的 0 基準點！
      const centerX = this.containerWidth / 2;
      const centerY = this.containerHeight /4;
  
      // 將 D3 的手動拖拽紀錄（Transform）平滑重設
      d3.select(this.svgRef.nativeElement)
        .transition()
        .duration(500) // 給予 0.5 秒的歸位動畫，讓鏡頭流暢地飛回 Leader 身上
        .call(
          d3.zoom<SVGSVGElement, unknown>().transform, 
          d3.zoomIdentity.translate(centerX, centerY).scale(this.currentK)
        )
        .on('end', () => {
          // 動態結束後立刻強制觸發一次 tick 確保相機咬死
          this.onTick();
        });
        
      // 為了避免動畫期間鏡頭跳動，先立刻執行一次更新
      this.onTick();
    }
  }
}
