import { Routes } from '@angular/router';
import { DashboardComponent } from './pages/dashboard/dashboard.component';
import { PerformanceComponent } from './pages/performance/performance.component';
import { ManageComponent } from './pages/manage/manage.component';
import { AlarmsComponent } from './pages/alarms/alarms.component';
import { SettingComponent } from './pages/setting/setting.component';
import { TopologyDeckComponent } from './pages/topology/topology-deck/topology-deck.component';

export const routes: Routes = [
  { path: '', component: DashboardComponent },
  { path: 'topology', component: TopologyDeckComponent },
  { path: 'performance', component: PerformanceComponent },
  { path: 'manage', component: ManageComponent },
  { path: 'alarms', component: AlarmsComponent },
  { path: 'setting', component: SettingComponent },
  { path: '**', redirectTo: '' },
];
