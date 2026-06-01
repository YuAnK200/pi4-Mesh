import { Component } from '@angular/core';
import { RouterLink, RouterLinkActive } from '@angular/router';
import { WebSocketService } from '../../services/websocket.service';

@Component({
  selector: 'app-navbar',
  standalone: true,
  imports: [RouterLink, RouterLinkActive],
  templateUrl: './navbar.component.html',
  styleUrl: './navbar.component.css',
})
export class NavbarComponent {
  connected = false;
  alarmCount = 0;

  constructor(ws: WebSocketService) {
    ws.connected$.subscribe(v => this.connected = v);
  }
}
