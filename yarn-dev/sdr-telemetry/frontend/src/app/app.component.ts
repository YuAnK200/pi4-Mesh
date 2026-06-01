import { Component, OnInit } from '@angular/core';
import { RouterOutlet } from '@angular/router';
import { NavbarComponent } from './components/navbar/navbar.component';
import { WebSocketService } from './services/websocket.service';

@Component({
  selector: 'app-root',
  standalone: true,
  imports: [RouterOutlet, NavbarComponent],
  template: `
    <app-navbar />
    <main class="app-content">
      <router-outlet />
    </main>
  `,
  styles: [`
    :host {
      display: flex;
      flex-direction: column;
      min-height: 100vh;
    }

    .app-content {
      flex: 1;
      overflow-y: auto;
    }
  `],
})
export class AppComponent implements OnInit {
  constructor(private wsSvc: WebSocketService) {}

  ngOnInit(): void {
    // Auto-connect on startup
    this.wsSvc.connect();
  }
}
