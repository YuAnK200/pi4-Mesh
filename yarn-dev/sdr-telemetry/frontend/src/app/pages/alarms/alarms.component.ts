import { Component, OnInit, OnDestroy } from '@angular/core';
import { CommonModule } from '@angular/common';
import { Subscription } from 'rxjs';
import { DroneStateService } from '../../services/drone-state.service';
import { Alarm } from '../../models/drone.model';

@Component({
  selector: 'app-alarms',
  standalone: true,
  imports: [CommonModule],
  templateUrl: './alarms.component.html',
  styleUrl: './alarms.component.css',
})
export class AlarmsComponent implements OnInit, OnDestroy {
  alarms: Alarm[] = [];
  activeCount = 0;
  private sub!: Subscription;

  constructor(private droneState: DroneStateService) {}

  ngOnInit(): void {
    this.sub = this.droneState.alarms$.subscribe((a) => {
      this.alarms = [...a].reverse(); // newest first
      this.activeCount = a.filter((x) => !x.acknowledged).length;
    });
  }

  ngOnDestroy(): void {
    this.sub?.unsubscribe();
  }

  acknowledge(id: string): void {
    this.droneState.acknowledgeAlarm(id);
  }

  formatTime(epoch: number): string {
    return new Date(epoch * 1000).toLocaleTimeString();
  }
}
