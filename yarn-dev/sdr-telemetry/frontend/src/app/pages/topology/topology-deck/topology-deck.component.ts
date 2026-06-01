import {
  Component, OnInit, OnDestroy, ElementRef, ViewChild, AfterViewInit, NgZone,
  signal,
} from '@angular/core';
import { CommonModule } from '@angular/common';
import { Subscription, interval, timer } from 'rxjs';
import { Deck, FlyToInterpolator } from '@deck.gl/core';
import { IconLayer } from '@deck.gl/layers';
import { ArcLayer } from '@deck.gl/layers';
import { DroneStateService } from '../../../services/drone-state.service';
import { TopoNode, TopoLink } from '../../../models/drone.model';

// OSM tile layer via deck.gl/carto or manual TileLayer
import { TileLayer } from '@deck.gl/geo-layers';
import { BitmapLayer } from '@deck.gl/layers';
import { TopologyComponent } from '../topology.component';
import { ScenegraphLayer } from '@deck.gl/mesh-layers';
import { ActivatedRoute } from '@angular/router';

@Component({
  selector: 'app-topology-deck',
  standalone: true,
  imports: [CommonModule, TopologyComponent],
  templateUrl: './topology-deck.component.html',
  styleUrl: './topology-deck.component.css',
})
export class TopologyDeckComponent implements OnInit, OnDestroy, AfterViewInit {
  @ViewChild('deckCanvas', { static: true }) canvasRef!: ElementRef<HTMLCanvasElement>;

  nodeCount = 0;
  linkCount = 0;
  tooltip: {
    visible: boolean; x: number; y: number;
    title: string; rows: { key: string; val: string; color?: string }[];
  } = { visible: false, x: 0, y: 0, title: '', rows: [] };

  private sub!: Subscription;
  private deck: Deck | null = null;
  // 記住目前 hover 的 id
  private hoveredNodeId: string | null = null;
  private hoveredLinkKey: string | null = null;
  private currentZoom = 17;
  private currentViewState = {
    longitude: 121.04245, 
    latitude: 24.776045, 
    pitch: 45 };

  activeToggle = signal<'M' | 'D'>('M');

  // Layer visibility toggles
  layerVisibility: Record<string, boolean> = {
    arcs:     true,
    tqLabels: true,
  };
 
  // @For in template
  layerItems = [
    { key: 'arcs',     label: 'Links' },
    { key: 'tqLabels', label: 'TQ Labels' },
  ];

  constructor(
    private droneState: DroneStateService,
    private ngZone: NgZone,
    private route: ActivatedRoute
  ) {}

  ngOnInit(): void {
    if(this.route.snapshot.url[0]?.path == 'topology') this.activeToggle.update(() => 'D');
    // Run interval outside Angular zone to avoid change detection on every tick
    this.ngZone.runOutsideAngular(() => {
      this.sub = interval(2000).subscribe(() => this.updateLayers());
    });
  }

  ngAfterViewInit(): void {
    const canvasEl = this.canvasRef.nativeElement;
    // 阻止右鍵選單跳出，這不會影響 deck.gl 捕捉右鍵的拖曳動作
    canvasEl.addEventListener('contextmenu', this.preventContextMenu);
    this.ngZone.runOutsideAngular(() => this.initDeck());
    this.updateLayers();
  }

  ngOnDestroy(): void {
    this.sub?.unsubscribe();
    this.deck?.finalize();
    this.canvasRef?.nativeElement.removeEventListener('contextmenu', this.preventContextMenu);
  }

  private preventContextMenu = (event: MouseEvent) => {
    event.preventDefault(); // 阻止右鍵選單
  };

  // ─── RSSI → colour ──────────────────────────────────────────────
  private rssiToColor(rssi: number): [number, number, number, number] {
    if (rssi >= -65) return [88, 166, 255, 200]; // accent-blue
    if (rssi >= -80) return [210, 153, 34, 200]; // warning-amber
    return [248, 81, 73, 200]                    // danger-red
  }

  // ─── TQ → arc colour ────────────────────────────────────────────
  private tqToColor(tq: number): [number, number, number, number] {
    if (tq >= 200) return [63, 185, 80, 200];   // success-green
    if (tq >= 100) return [210, 153, 34, 200];  // warning-amber
    if (tq > 0)   return [248, 81, 73, 200];    // danger-red
    return [110, 118, 129, 120];                // muted-darkgray
  }

  // ─── Init Deck.gl ────────────────────────────────────────────────
  private initDeck(): void {
    const self = this;  // ← 保存 this 參考
    this.deck = new Deck({
      canvas: this.canvasRef.nativeElement,
      initialViewState: {
        longitude: 121.04245, 
        latitude: 24.776045, 
        zoom: 17,       
        pitch: 45,      // tilt for 3D arc effect
        bearing: 0,
      },
      controller: true,
      layers: [],
      // Tooltip handled manually via Angular template
      onHover: (info: any) => this.ngZone.run(() => this.handleHover(info)),
      getTooltip: () => null, // disable built-in tooltip
      onViewStateChange: ({ viewState }) => {
        self.currentZoom = (viewState as any).zoom;
        self.currentViewState = { longitude: viewState.longitude, latitude: viewState.latitude, pitch: (viewState as any).pitch };
        self.deck!.setProps({ viewState });
      },
    });
  }

  // ─── Build & push layers ─────────────────────────────────────────
  private updateLayers(): void {
    if (!this.deck) return;

    const topo = this.droneState.getTopology();

    this.ngZone.run(() => {
      this.nodeCount = topo.nodes.length;
      this.linkCount = topo.links.length;
    });

    // OSM basemap via TileLayer
    const osmLayer = new TileLayer({
      id: 'osm',
      data: 'https://tile.openstreetmap.org/{z}/{x}/{y}.png',
      maxRequests: 6,
      pickable: false,
      tileSize: 256,
      maxZoom: 19,
      renderSubLayers: (props: any) => {
        const { boundingBox } = props.tile;
        return new BitmapLayer(props, {
          data: undefined,
          image: props.data,
          bounds: [
            boundingBox[0][0], boundingBox[0][1],
            boundingBox[1][0], boundingBox[1][1],
          ],
        });
      },
    });

    if (topo.nodes.length === 0) {
      this.deck.setProps({ layers: [osmLayer]});  
      return
    };

    // Nodes — ScenegraphLayer，用無人機 glb 模型取代圓點
    const DRONE_MODEL_URL = '/assets/models/Drone_pitch90.glb';

    // 把沒有 GPS 的節點排列在地圖左下角邊緣
    const gpsNodes    = topo.nodes.filter(n => n.latitude != null && n.longitude != null);
    const noGpsNodes  = topo.nodes.filter(n => n.latitude == null || n.longitude == null);

    const container = this.canvasRef.nativeElement;
    const width  = container.clientWidth;
    const height = container.clientHeight;

    const metersPerPx = 156543.03392 * Math.cos(this.currentViewState.latitude * Math.PI / 180) / Math.pow(2, this.currentZoom);
    const degPerPx = metersPerPx / 111320;
    const pitchRad = (this.currentViewState.pitch ?? 45) * Math.PI / 180;
    const pitchOffsetPx = (height / 7) * Math.sin(pitchRad);  
    const bottomOffsetPx = height / 7 + pitchOffsetPx;
    
    const gridOriginLng = this.currentViewState.longitude - (width / 5) * degPerPx;
    const gridOriginLat = this.currentViewState.latitude  - bottomOffsetPx * degPerPx;

    const noGpsWithPos = noGpsNodes.map((n, i) => ({
      ...n,
      longitude: gridOriginLng + i * degPerPx * 40,
      latitude:  gridOriginLat,
      altitude:  n.altitude ?? 0,
    }));

    const allNodes = [...gpsNodes, ...noGpsWithPos];

    // Build node lookup for arc endpoints
    const nodeMap = new Map<string, TopoNode>(allNodes.map(n => [n.id, n]));

    // Resolve link source/target to node objects
    const resolvedLinks = this.resolveLinks({ ...topo, nodes: allNodes }, nodeMap);

    const nodeLayer = new ScenegraphLayer<TopoNode>({
      id: 'nodes',
      data: allNodes,
      pickable: true,
      scenegraph: DRONE_MODEL_URL,
      getPosition: (d: TopoNode) => [d.longitude!, d.latitude!, (d.altitude ?? 0)],
      // 根據 zoom 動態縮放：zoom 15 時 sizeScale=80，每降一級縮小一半
      sizeScale: Math.max(1, 80 / Math.pow(2, this.currentZoom - 15)),
      // 顏色 tint：依 RSSI / online 狀態著色
      getColor: (d: TopoNode) => d.online
        ? this.rssiToColor(d.rssi ?? -90)
        : [100, 116, 139, 180],
      // hover 時透過 transform matrix 放大 1.5 倍
      getTransformMatrix: (d: TopoNode) => {
        const s = d.id === this.hoveredNodeId ? 1.5 : 1.0;
        // column-major 4x4 scaled identity matrix
        return [s,0,0,0, 0,s,0,0, 0,0,s,0, 0,0,0,1];
      },
      _lighting: 'pbr',
      updateTriggers: {
        getColor: topo.nodes.map(n => `${n.rssi}-${n.online}`),
        getTransformMatrix: this.hoveredNodeId,
        sizeScale: this.currentZoom,
      },
      onClick: (info) => {
        const node = info.object;
        if (!node) return;
        const longitude = node.longitude ?? 121;
        const latitude = node.latitude ?? 24;
        
        this.deck!.setProps({
          viewState: {
            longitude,
            latitude,
            zoom: Math.max(20, this.currentZoom),
            pitch: 30,
            bearing: 0,
            transitionDuration: 1500,
            transitionInterpolator: new FlyToInterpolator({ speed: 1.5 }),
          },
        });
      },
    });
    
    // Links — ArcLayer, arc height driven by avg altitude of endpoints
    const arcLayer = new ArcLayer({
      id: 'arcs',
      data: resolvedLinks,
      pickable: true,
      getWidth: (d: any) => {
        const key = `${d.srcNode?.id}-${d.tgtNode?.id}`;
        return key === this.hoveredLinkKey ? 5 : 2;  // hover 時變粗
      },
      getHeight: (d: any) => {
        // normalise avg altitude to 0.1–0.8 arc height
        const avgAlt = ((d.srcNode.altitude ?? 50) + (d.tgtNode.altitude ?? 50)) / 2;
        return 0.1 + (Math.min(avgAlt, 500) / 500) * 0.7;
      },
      // 改成明確帶 altitude 作為 z，弧線就從柱頂飛出
      getSourcePosition: (d: any) => [
        d.srcNode.longitude!,
        d.srcNode.latitude!,
        d.srcNode.altitude ?? 0,   // 已經是這樣，確認有值就好
      ],
      getTargetPosition: (d: any) => [
        d.tgtNode.longitude!, d.tgtNode.latitude!, d.tgtNode.altitude ?? 0,
      ],
      getSourceColor: (d: any) => this.invertColor(this.tqToColor(d.tq)),
      getTargetColor: (d: any) => this.invertColor(this.tqToColor(d.tq)),
      updateTriggers: {
        getWidth: this.hoveredLinkKey,
        getSourceColor: resolvedLinks.map((l: any) => l.tq),
        getTargetColor: resolvedLinks.map((l: any) => l.tq),
        getHeight: resolvedLinks.map((l: any) => l.srcNode.altitude + l.tgtNode.altitude),
      },
    });

    const tqIconData = resolvedLinks
      .filter((l: any) => l.tq > 0)
      .map((l: any) => {
        const label = `TQ ${l.tq}`;
        const icon = this.createLabelIcon(label, {
          textColor: l.tq >= 200 ? '#2c8138'
            : l.tq >= 100 ? '#a77a1b'
            : '#ec1409',
        });
      return { link: l, icon };
    });

    const tqLabelLayer = new IconLayer({
      id: 'tq-labels',
      data: this.currentZoom >= 14 ? tqIconData : [],  // ← zoom 不夠就不顯示,
      pickable: false,
      billboard: true,
      getPosition: (d: any) => {
        // 經緯度中點
        const midLng = (d.link.srcNode.longitude! + d.link.tgtNode.longitude!) / 2;
        const midLat = (d.link.srcNode.latitude!  + d.link.tgtNode.latitude!)  / 2;
        const maxAlt = Math.max(d.link.srcNode.altitude ?? 50, d.link.tgtNode.altitude ?? 50);
        return [midLng, midLat, maxAlt];
      },
      getIcon: (d: any) => ({
        url: d.icon.url,
        width: d.icon.width,
        height: d.icon.height,
        anchorX: d.icon.width / 2,
        anchorY: d.icon.height / 2,
      }),
      getSize: (d: any) => d.icon.height,
      sizeUnits: 'pixels',
      parameters: { depthCompare: 'always' },
      updateTriggers: {
        getIcon: resolvedLinks.map((l: any) => l.tq),
        getPosition: resolvedLinks.map((l: any) =>
          `${l.srcNode?.altitude}-${l.tgtNode?.altitude}`),
      },
    });
    
    const vis = this.layerVisibility;
    this.deck.setProps({ layers: [
      osmLayer,
      vis['arcs']     ? arcLayer      : null,
      vis['tqLabels'] ? tqLabelLayer  : null,
      nodeLayer,
    ].filter(Boolean) });
  
    // interval 每次都刷新 tooltip 數值
    this.ngZone.run(() => this.refreshTooltip(topo, resolvedLinks));
  }

  //
  private iconCache = new Map<string, { url: string; width: number; height: number }>();
 
  private createLabelIcon(text: string, options: {
    fontSize?: number;
    paddingX?: number;
    paddingY?: number;
    radius?: number;
    bgColor?: string;
    textColor?: string;
    borderColor?: string;
    borderWidth?: number;
  } = {}): { url: string; width: number; height: number } {
    const {
      fontSize = 10,
      paddingX = 9,
      paddingY = 4,
      radius = 6,
      bgColor = '#ffffff99',
      textColor = 'rgb(3,3,3)'
    } = options;
    const cacheKey = `${text}__${options.borderColor ?? ''}`;
    if (this.iconCache.has(cacheKey)) return this.iconCache.get(cacheKey)!;
    const canvas = document.createElement('canvas');
    const ctx = canvas.getContext('2d')!;
  
    ctx.font = `500 ${fontSize}px "JetBrains Mono", monospace`;
    const textWidth = ctx.measureText(text).width;
    const width  = Math.ceil(textWidth + paddingX * 2);
    const height = Math.ceil(fontSize + paddingY * 2);
  
    canvas.width  = width;
    canvas.height = height;
  
    // 重設字型（resize canvas 後會重置）
    ctx.font = `500 ${fontSize}px "JetBrains Mono", monospace`;
  
    // 圓角矩形背景
    ctx.beginPath();
    ctx.moveTo(radius, 0);
    ctx.lineTo(width - radius, 0);
    ctx.quadraticCurveTo(width, 0, width, radius);
    ctx.lineTo(width, height - radius);
    ctx.quadraticCurveTo(width, height, width - radius, height);
    ctx.lineTo(radius, height);
    ctx.quadraticCurveTo(0, height, 0, height - radius);
    ctx.lineTo(0, radius);
    ctx.quadraticCurveTo(0, 0, radius, 0);
    ctx.closePath();
  
    ctx.fillStyle = bgColor;
    ctx.fill();

    // 文字
    ctx.fillStyle = textColor;
    ctx.textAlign = 'center';
    ctx.textBaseline = 'middle';
    ctx.fillText(text, width / 2, height / 2);

    const icon = { url: canvas.toDataURL(), width, height };
    this.iconCache.set(cacheKey, icon);
    return icon;
  }

  /**
   * 對應 CSS filter: invert(100%) hue-rotate(180deg) brightness(95%) contrast(90%)
   * 套用在 RGB 顏色上的數學轉換
   */
  private invertColor([r, g, b, a = 255]: [number, number, number, number?]): [number, number, number, number] {
    // 1. invert(100%): 255 - c
    let nr = 255 - r;
    let ng = 255 - g;
    let nb = 255 - b;

    // 2. hue-rotate(180deg): 在 HSL 空間旋轉色相 180 度
    [nr, ng, nb] = this.hueRotate180(nr, ng, nb);

    // 3. brightness(95%): 乘以 0.95
    nr = nr * 0.95;
    ng = ng * 0.95;
    nb = nb * 0.95;

    // 4. contrast(90%): (c - 128) * 0.9 + 128
    nr = (nr - 128) * 0.9 + 128;
    ng = (ng - 128) * 0.9 + 128;
    nb = (nb - 128) * 0.9 + 128;

    return [
      Math.round(Math.max(0, Math.min(255, nr))),
      Math.round(Math.max(0, Math.min(255, ng))),
      Math.round(Math.max(0, Math.min(255, nb))),
      a,
    ];
  }

  private hueRotate180(r: number, g: number, b: number): [number, number, number] {
    // RGB → HSL
    const rn = r / 255, gn = g / 255, bn = b / 255;
    const max = Math.max(rn, gn, bn);
    const min = Math.min(rn, gn, bn);
    const l = (max + min) / 2;
    let h = 0, s = 0;

    if (max !== min) {
      const d = max - min;
      s = l > 0.5 ? d / (2 - max - min) : d / (max + min);
      switch (max) {
        case rn: h = ((gn - bn) / d + (gn < bn ? 6 : 0)) / 6; break;
        case gn: h = ((bn - rn) / d + 2) / 6; break;
        case bn: h = ((rn - gn) / d + 4) / 6; break;
      }
    }

    // hue + 180deg
    h = (h + 0.5) % 1;

    // HSL → RGB
    if (s === 0) {
      const v = Math.round(l * 255);
      return [v, v, v];
    }
    const hue2rgb = (p: number, q: number, t: number) => {
      if (t < 0) t += 1;
      if (t > 1) t -= 1;
      if (t < 1/6) return p + (q - p) * 6 * t;
      if (t < 1/2) return q;
      if (t < 2/3) return p + (q - p) * (2/3 - t) * 6;
      return p;
    };
    const q = l < 0.5 ? l * (1 + s) : l + s - l * s;
    const p = 2 * l - q;
    return [
      Math.round(hue2rgb(p, q, h + 1/3) * 255),
      Math.round(hue2rgb(p, q, h)       * 255),
      Math.round(hue2rgb(p, q, h - 1/3) * 255),
    ];
  }

  // ─── Hover tooltip ───────────────────────────────────────────────
  private handleHover(info: any): void {
    if (!info.object) {
      this.hoveredNodeId = null;
      this.hoveredLinkKey = null;
      this.tooltip.visible = false;
      this.updateLayers();   // ← 離開時也要還原線寬
      return;
    }
  
    const TOOLTIP_H = 150;  // max tooltip 高度（px）
    const MARGIN_TOP    = 150;
    const MARGIN_BOTTOM = 34;

    this.tooltip.x = info.x + 12;

    this.tooltip.y = (info.y + TOOLTIP_H + MARGIN_TOP > window.innerHeight)
      ? info.y - TOOLTIP_H - MARGIN_BOTTOM      // 超出下邊 → 往上
      : info.y + 12;
    this.tooltip.visible = true;
  
    const d = info.object;
    if (d.latitude != null) {
      this.hoveredNodeId = (d as TopoNode).id;
      this.hoveredLinkKey = null;
      this.tooltip.title = (d as TopoNode).label;
    } else {
      this.hoveredNodeId = null;
      this.hoveredLinkKey = `${d.srcNode?.id}-${d.tgtNode?.id}`;
      this.tooltip.title = `${d.srcNode?.label} → ${d.tgtNode?.label}`;
    }

    this.updateLayers();   // ← hover 時立即重建 layer 套用新寬度

    // 立即用最新的 topo 資料刷新，不等 interval
    const topo = this.droneState.getTopology();
    const nodeMap = new Map<string, TopoNode>(topo.nodes.map(n => [n.id, n]));
    const resolvedLinks = this.resolveLinks(topo, nodeMap);
    this.ngZone.run(() => this.refreshTooltip(topo, resolvedLinks));
  }

  private refreshTooltip(topo: { nodes: TopoNode[], links: any[] }, resolvedLinks: any[]): void {
    if (!this.tooltip.visible) return;
  
    if (this.hoveredNodeId) {
      const node = topo.nodes.find(n => n.id === this.hoveredNodeId);
      if (!node) return;
      this.tooltip.title = node.label;
      this.tooltip.rows = [
        { key: 'Status',    val: node.online ? 'Online' : 'Offline', color: node.online ? 'var(--success)' : 'var(--text-secondary)' },
        { key: 'RSSI',      val: `${node.rssi ?? '—'} dBm`,          color: this.rssiLabel(node.rssi) },
        { key: 'Altitude',  val: `${node.altitude ?? '—'} m` },
        { key: 'TQ avg',    val: node.tq_avg != null ? `${node.tq_avg}` : '—' },
        { key: 'Neighbors', val: `${node.neighbor_count ?? 0}` },
        { key: 'IP',        val: node.id ?? '—' },
      ];
    }
  
    if (this.hoveredLinkKey) {
      const link = resolvedLinks.find(
        (l: any) => `${l.srcNode?.id}-${l.tgtNode?.id}` === this.hoveredLinkKey
      );
      if (!link) return;
      this.tooltip.title = `${link.srcNode?.label} → ${link.tgtNode?.label}`;
      this.tooltip.rows = [
        { key: 'TQ',      val: `${link.tq}`, color: this.tqLabel(link.tq) },
        { key: 'Src alt', val: `${link.srcNode?.altitude ?? '—'} m` },
        { key: 'Tgt alt', val: `${link.tgtNode?.altitude ?? '—'} m` },
      ];
    }
  }

  private resolveLinks(
    topo: { nodes: TopoNode[], links: TopoLink[] },
    nodeMap: Map<string, TopoNode>
  ): any[] {
    return topo.links
      .map(l => {
        const srcId = typeof l.source === 'string' ? l.source : (l.source as any).id;
        const tgtId = typeof l.target === 'string' ? l.target : (l.target as any).id;
        const src = nodeMap.get(srcId);
        const tgt = nodeMap.get(tgtId);
        if (!src || !tgt) return null;
        return { ...l, srcNode: src, tgtNode: tgt };
      })
      .filter(Boolean);
  }

  private tqLabel(tq: number): string {
    if (tq >= 200) return 'var(--success)';
    if (tq >= 100) return 'var(--warning)';
    if (tq > 0) return 'var(--danger)';
    return 'var(--text-muted)';
  }

  private rssiLabel(rssi: number): string {
    if (rssi >= -65) return '#2ea043';   // Strong
    if (rssi >= -80) return '#9e6a03';   // Medium
    return '#da3633';                    // Weak
  }

  toggle(){
    this.activeToggle.update(val => val === 'M' ? 'D' : 'M');
    // 先取消舊的，避免重複建立
    if (this.sub) { this.sub.unsubscribe(); }

    if (this.activeToggle()=='M') {
      // 顯示時，在 Angular 區域外啟動計時器以確保高效能
      this.ngZone.runOutsideAngular(() => {
        this.sub = timer(0, 2000).subscribe(() => this.updateLayers());
      });
    } else {
      console.log('父組件已隱藏，Interval 已完全釋放');
    }
  }
  
  toggleLayer(key: string): void {
    this.layerVisibility[key] = !this.layerVisibility[key];
    this.updateLayers();
  }
}
