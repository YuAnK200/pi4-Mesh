# Drone-16 Kernel 升級計畫

## 目標

將 drone-16 的 kernel 從 `6.12.62` 升級到 `6.18.9`，使 USB 網卡 (MediaTek MT7921U) 支援 IBSS mode。

---

## 當前狀態

| 節點 | Kernel | USB NIC (wlan2) | IBSS 支援 |
|------|--------|-----------------|-----------|
| drone-15 | **6.18.9-v8-16k+** | MT7921U | ✓ |
| drone-16 | **6.12.62+rpt-rpi-2712** | MT7921U | ✗ |

### 症狀

```bash
# drone-16 的 phy2 不支援 IBSS
$ iw phy phy2 info | grep -A5 "Supported interface modes"
    Supported interface modes:
         * managed
         * AP
         * AP/VLAN
         * monitor
         * P2P-client
    # 注意：沒有 IBSS

# drone-15 的 phy1 支援 IBSS
$ iw phy phy1 info | grep -A5 "Supported interface modes"
    Supported interface modes:
         * IBSS      # ✓
         * managed
         * AP
         ...
```

---

## 環境資訊

### Drone-16 硬體
- 樹莓派 5 (RPi 5)
- 內建 Broadcom BCM4345 (SDIO) → wlan0
- Intel WiFi → wlan1
- **MediaTek MT7921U (USB)** → wlan2

### 無線介面 (udev 固定命名)
```bash
# /etc/udev/rules.d/72-wireless-names.rules
SUBSYSTEM=="net", ACTION=="add", ATTR{address}=="2c:cf:67:de:45:74", NAME="wlan0"  # Broadcom
SUBSYSTEM=="net", ACTION=="add", ATTR{address}=="ac:45:ef:1e:e7:a9", NAME="wlan1"  # Intel
# wlan2 (MT7921U) 需要補上:
SUBSYSTEM=="net", ACTION=="add", ATTR{address}=="00:c0:ca:ba:62:3b", NAME="wlan2"  # MediaTek
```

### 管理資訊
- 管理 IP: `10.101.129.16`
- batman IP: `10.0.0.16`
- SSH: `ssh 10.101.129.16`

---

## 升級步驟

### 1. 備份

```bash
ssh 10.101.129.16

# 備份當前 kernel
sudo cp /boot/firmware/config.txt /boot/firmware/config.txt.bak
sudo cp /boot/firmware/cmdline.txt /boot/firmware/cmdline.txt.bak
```

### 2. 更新系統

```bash
sudo apt update
sudo apt full-upgrade -y
```

### 3. 安裝 6.18 kernel

```bash
# 方法 A: 使用 rpi-update (取得最新 kernel)
sudo rpi-update

# 方法 B: 如果 6.18 已在 stable repo
sudo apt install linux-image-6.18...  # (確認正確套件名稱)
```

### 4. 重啟並驗證

```bash
sudo reboot

# 等待重啟後
ssh 10.101.129.16 "uname -r"
# 預期: 6.18.9-v8-16k+ 或類似

# 驗證 IBSS 支援
ssh 10.101.129.16 "iw phy phy2 info | grep -A5 'Supported interface modes'"
# 預期: 應該包含 IBSS
```

### 5. 補上 udev rules

```bash
ssh 10.101.129.16 "sudo tee /etc/udev/rules.d/72-wireless-names.rules > /dev/null" << 'EOF'
# wlan0 = Broadcom BCM4345 (SDIO)
SUBSYSTEM=="net", ACTION=="add", ATTR{address}=="2c:cf:67:de:45:74", NAME="wlan0"

# wlan1 = Intel
SUBSYSTEM=="net", ACTION=="add", ATTR{address}=="ac:45:ef:1e:e7:a9", NAME="wlan1"

# wlan2 = MediaTek MT7921U (USB)
SUBSYSTEM=="net", ACTION=="add", ATTR{address}=="00:c0:ca:ba:62:3b", NAME="wlan2"
EOF

sudo udevadm control --reload-rules
sudo reboot
```

### 6. 最終驗證

```bash
# 確認介面對應
ssh 10.101.129.16 "for i in wlan0 wlan1 wlan2; do echo \"\$i: \$(cat /sys/class/net/\$i/address)\"; done"

# 預期:
# wlan0: 2c:cf:67:de:45:74 (Broadcom)
# wlan1: ac:45:ef:1e:e7:a9 (Intel)
# wlan2: 00:c0:ca:ba:62:3b (MediaTek)

# 確認 IBSS 支援
ssh 10.101.129.16 "iw phy phy2 info | grep 'IBSS'"
# 預期: * IBSS 或 Device supports RSN-IBSS
```

---

## 風險

| 風險 | 緩解措施 |
|------|----------|
| Kernel 升級失敗 | 備份 config.txt, cmdline.txt |
| 驅動不相容 | 確認 mt7921u 驅動在 6.18 中可用 |
| 介面名稱改變 | 已有 udev rules 固定命名 |
| 無法 SSH | 保持實體存取能力 |

---

## 完成標準

- [ ] `uname -r` 顯示 6.18.x
- [ ] `iw phy phy2 info` 顯示 IBSS 支援
- [ ] 三個無線介面名稱正確 (wlan0=Broadcom, wlan1=Intel, wlan2=MediaTek)
- [ ] 可以建立 IBSS mesh 連線

---

## 下一步

升級完成後，通知我繼續 USB NIC 效能測試。
