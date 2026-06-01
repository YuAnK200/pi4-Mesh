import { Injectable } from '@angular/core';
import { Observable, Subject, timer } from 'rxjs';
import { share } from 'rxjs/operators';
import { webSocket, WebSocketSubject } from 'rxjs/webSocket';
import { CommandRequest, CommandResponse } from '../models/drone.model';
import { WebSocketService } from './websocket.service';

@Injectable({ providedIn: 'root' })
export class CommandService {
  private cmdSocket$: WebSocketSubject<any> | null = null;
  private responseSubject = new Subject<CommandResponse>();
  private reconnectInterval = 3000;

  response$: Observable<CommandResponse> = this.responseSubject.asObservable().pipe(share());

  constructor(private wsSvc: WebSocketService) {}

  sendCommand(target: string, command: string, timeoutMs = 30000): void {
    this.ensureConnected();
    const req: CommandRequest = {
      action: 'cmd',
      target,
      command,
      timeout_ms: timeoutMs,
    };
    this.cmdSocket$?.next(req);
  }

  setRole(target: string, role: 'leader' | 'follower'): void {
    this.ensureConnected();
    const req: CommandRequest = {
      action: 'set_role',
      target,
      role,
    };
    this.cmdSocket$?.next(req);
  }

  private ensureConnected(): void {
    if (this.cmdSocket$) return;
    const url = this.wsSvc.getUrl();

    this.cmdSocket$ = webSocket<any>({
      url: `${url}/ws/cmd`,
      openObserver: {
        next: () => console.log('[WS] Cmd connected'),
      },
      closeObserver: {
        next: () => {
          console.log('[WS] Cmd disconnected');
          this.cmdSocket$ = null;
        },
      },
    });

    this.cmdSocket$.subscribe({
      next: (msg) => this.responseSubject.next(msg),
      error: (err) => {
        console.error('[WS] Cmd error:', err);
        this.cmdSocket$ = null;
      },
    });
  }
}
