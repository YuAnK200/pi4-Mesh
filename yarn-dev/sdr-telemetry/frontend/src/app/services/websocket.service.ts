import { Injectable } from '@angular/core';
import { BehaviorSubject, Observable, Subject, Subscription, timer } from 'rxjs';
import { share } from 'rxjs/operators';
import { webSocket, WebSocketSubject } from 'rxjs/webSocket';
import { FleetState } from '../models/drone.model';

@Injectable({ providedIn: 'root' })
export class WebSocketService {
  private stateSocket$: WebSocketSubject<FleetState> | null = null;
  private stateSubject = new Subject<FleetState>();
  private connectedSubject = new BehaviorSubject<boolean>(false);
  private wsUrl = `ws://${window.location.hostname}:8765`;
  private reconnectInterval = 3000;
  private reconnectTimer?: Subscription;
  private isReconnecting = false;

  state$: Observable<FleetState> = this.stateSubject.asObservable().pipe(share());
  connected$: Observable<boolean> = this.connectedSubject.asObservable();

  connect(url?: string): void {
    if (url) this.wsUrl = url;
    else this.wsUrl = this.getUrl();
    this.connectState();
  }

  disconnect(): void {
    this.stateSocket$?.complete();
    this.stateSocket$ = null;
  }

  public setUrl(url: string): void {
    this.wsUrl = url;
    this.reconnectTimer?.unsubscribe();
    this.connectState();
  }

  getUrl(): string {
     // 優先從儲存空間拿，沒有就拿當前網址
     const savedIp = localStorage.getItem('ws_ip');
     const ws_ip = savedIp || `${window.location.hostname}:8765`;
     return `ws://${ws_ip}`;
  }

  private connectState(): void {
    this.stateSocket$?.complete();
    this.stateSocket$ = webSocket<FleetState>({
      url: `${this.wsUrl}/ws/state`,
      deserializer: (e: MessageEvent) => JSON.parse(e.data),
      openObserver: {
        next: () => {
          console.log('[WS] State connected');
          this.isReconnecting = false;
          this.connectedSubject.next(true);
        },
      },
      closeObserver: {
        next: () => {
          console.log('[WS] State disconnected, reconnecting...');
          this.connectedSubject.next(false);
          queueMicrotask(() => {
            if (this.isReconnecting) return;
            this.scheduleReconnect();
          });
        },
      },
    });

    this.stateSocket$.subscribe({
      next: (state) => this.stateSubject.next(state),
      error: (err) => {
        console.error('[WS] State error:', err);
        this.connectedSubject.next(false);
        queueMicrotask(() => {
          if (this.isReconnecting) return;
          this.scheduleReconnect();
        });
      },
    });
  }

  private scheduleReconnect(): void {
    if (this.isReconnecting) return; // 已在排程中，忽略重複呼叫
    this.isReconnecting = true;

    console.log(`[WS] Reconnecting in ${this.reconnectInterval}ms`);
  
    this.reconnectTimer?.unsubscribe();
    this.reconnectTimer = timer(this.reconnectInterval).subscribe(() => {
      this.isReconnecting = false; // 重連執行前重置
      this.connectState();
    });
  }
}
