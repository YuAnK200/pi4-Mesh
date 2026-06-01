import { Component, OnInit, OnDestroy } from '@angular/core';
import { CommonModule } from '@angular/common';
import { FormsModule } from '@angular/forms';
import { Subscription } from 'rxjs';
import { DroneStateService } from '../../services/drone-state.service';
import { CommandService } from '../../services/command.service';
import { DroneState, CommandResponse } from '../../models/drone.model';

@Component({
  selector: 'app-manage',
  standalone: true,
  imports: [CommonModule, FormsModule],
  templateUrl: './manage.component.html',
  styleUrl: './manage.component.css',
})
export class ManageComponent implements OnInit, OnDestroy {
  drones: DroneState[] = [];
  selectedDrone = '';
  displayCommand = '';
  command = '';
  timeoutMs = 30000;
  lastResponse: CommandResponse | null = null;
  activeTab: 'console' | 'role' = 'console';

  private droneSub!: Subscription;
  private cmdSub!: Subscription;

  constructor(
    private droneState: DroneStateService,
    private cmdService: CommandService
  ) {}

  ngOnInit(): void {
    this.droneSub = this.droneState.drones$.subscribe((d) => {
      this.drones = d.sort((a, b) => a.drone_ip.localeCompare(b.drone_ip));
    });
    this.cmdSub = this.cmdService.response$.subscribe((r) => {
      this.lastResponse = r;
    });
  }

  ngOnDestroy(): void {
    this.droneSub?.unsubscribe();
    this.cmdSub?.unsubscribe();
  }

  selectDrone(ip: string): void {
    this.selectedDrone = this.selectedDrone === ip ? '' : ip;
  }

  sendCommand(): void {
    if (!this.selectedDrone || !this.command) return;
    this.cmdService.sendCommand(this.selectedDrone, this.command, this.timeoutMs);
  }

  setRole(ip: string, role: 'leader' | 'follower'): void {
    this.cmdService.setRole(ip, role);
  }

  onCommandInput(val: string): void {
    this.displayCommand = val;
    this.command = val;
  }

  quickCommand(cmd: string, label: string): void {
    if (!this.selectedDrone) return;
    this.displayCommand = label;
    this.command = cmd;
    this.sendCommand();
  }

  formatOutput(stdout: string): string {
    return stdout
      .split('\n')
      .filter((line) => !line.startsWith('[B.A.T.M.A.N.'))
      .join('\n')
      .trim();
  }
}
