import { Component } from '@angular/core';
import { FormBuilder, FormGroup, FormsModule, ReactiveFormsModule, Validators } from '@angular/forms';
import { WebSocketService } from '../../services/websocket.service';

@Component({
  selector: 'app-setting',
  imports: [FormsModule, ReactiveFormsModule],
  templateUrl: './setting.component.html',
  styleUrl: './setting.component.scss'
})
export class SettingComponent {
  ipForm: FormGroup;
  // IP 正則表達式 (簡單版)
  ipPattern = /^((localhost)|((25[0-5]|(2[0-4]|1\d|[1-9]|)\d)\.?\b){4})(:[0-9]{1,5})?$/;

  constructor(
    private webService: WebSocketService,
    private fb: FormBuilder
  ) {
    this.ipForm = this.fb.group({
      ipAddress: ['', [Validators.required, Validators.pattern(this.ipPattern)]]
    });
  }
  ngOnInit(): void {
    this.getUrl();
  }
  
  getUrl(): void {
    var url = this.webService.getUrl();
    console.log(url.slice(5))
    this.ipForm.patchValue({
      ipAddress: url.slice(5)
    });

  }

  save(): void {
    const newIp = this.ipForm.value.ipAddress;
    localStorage.setItem('ws_ip', newIp);
    this.webService.setUrl(`ws://${newIp}`);
    this.ipForm.markAsPristine();
    this.ipForm.markAsUntouched();
  }
}
