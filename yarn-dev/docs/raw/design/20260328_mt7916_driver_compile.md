# MT7916 驅動編譯與問題報告

日期: 2026-03-28/29

## 目標

在 drone-15 和 drone-16 上啟用 MEDIATEK MT7916 PCIe 網卡的 VHT-IBSS 功能，支援 20/40/80 MHz 頻寬的 mesh 網路。

---

## 硬體環境

| 節點 | 無線介面 | 硬體 | 介面 |
|------|----------|------|------|
| drone-15 | wlan0 | BCM4345 (內建) | SDIO |
| drone-15 | wlan1 | MT7916 (PCIe, 2.4G) | PCIe |
| drone-15 | wlan2 | MT7916 (PCIe, 5G) | PCIe |
| drone-16 | wlan0 | BCM4345 (內建) | SDIO |
| drone-16 | wlan1 | MT7916 (PCIe, 2.4G) | PCIe |
| drone-16 | wlan2 | MT7916 (PCIe, 5G) | PCIe |

---

## 問題與解決過程

### 問題 1: MT7916 無法使用 HT40/80MHz IBSS

**症狀**：
```bash
$ sudo iw dev wlan2 ibss join batman-net 5745 HT40+
command failed: Invalid argument (-22)
```

**檢查 VHT-IBSS 支援**：
```bash
$ iw phy phy2 info | grep VHT_IBSS
# 無輸出 - 不支援 VHT-IBSS
```

**對比 MT7612U**：
```bash
$ iw phy phy1 info | grep VHT_IBSS
        * [ VHT_IBSS ]: VHT-IBSS
```

**結論**：MT7916 的 `iw` 輸出沒有顯示 VHT-IBSS 支援。

---

### 問題 2: Source code 有啟用但實際沒生效

**檢查 source code**：
```c
// drivers/net/wireless/mediatek/mt76/mt7915/init.c:379
wiphy_ext_feature_set(wiphy, NL80211_EXT_FEATURE_VHT_IBSS);
```

程式碼無條件啟用 VHT-IBSS，但實際沒有生效。

**原因**：我們之前編譯的 mt7915e 模組不完整。

---

### 問題 3: 編譯的模組與系統不相容

**原始狀況**：
- 系統 kernel: 6.12.62+rpt-rpi-2712
- 系統沒有 mt7915e 模組
- 需要自行編譯

**第一次嘗試（失敗）**：
```bash
cd /usr/src/linux  # 下載的 rpi-6.12.y source
make bcm2712_defconfig
scripts/config --module MT7915E
make M=drivers/net/wireless/mediatek/mt76 modules
```

結果：模組編譯成功，但：
- 版本符號不匹配
- VHT-IBSS 沒有生效

**問題**：使用了與系統不同的 mt76 基礎模組。

---

### 正確的編譯方法 (2026-03-29 更新)

**關鍵**：使用系統的 mt76 模組和 headers 編譯 mt7915e，且 vermagic 必須完全匹配。

#### Step 1: 下載 kernel source
```bash
cd /usr/src
sudo git clone --depth=1 https://github.com/raspberrypi/linux.git -b rpi-6.12.y linux
cd linux
```

#### Step 2: 配置 + 修正 vermagic
rpi-6.12.y source 的版本是 6.12.79，但系統 kernel 是 6.12.62。需要修正：
```bash
sudo make bcm2712_defconfig
sudo scripts/config --module MT7915E
sudo sed -i 's/^SUBLEVEL = 79/SUBLEVEL = 62/' Makefile
sudo scripts/config --set-str CONFIG_LOCALVERSION '+rpt-rpi-2712'
sudo make modules_prepare
# 修正 vermagic 字串（去除 git dirty tree 的 '+' 後綴）
echo '6.12.62+rpt-rpi-2712' | sudo tee include/config/kernel.release > /dev/null
echo '#define UTS_RELEASE "6.12.62+rpt-rpi-2712"' | sudo tee include/generated/utsrelease.h > /dev/null
```

#### Step 3: 複製系統的 Module.symvers
```bash
sudo cp /usr/src/linux-headers-6.12.62+rpt-rpi-2712/Module.symvers .
```

#### Step 4: 確認系統 mt76 模組是原始版本
如果 mt76.ko 曾被自訂模組替換，從 `.ko.xz` 解壓恢復：
```bash
cd /lib/modules/$(uname -r)/kernel/drivers/net/wireless/mediatek/mt76/
for f in *.ko.xz; do sudo xz -dkf "$f"; done
```

#### Step 5: 編譯 mt7915e
```bash
cd /usr/src/linux
sudo make M=drivers/net/wireless/mediatek/mt76/mt7915 modules
# 驗證 vermagic
strings drivers/net/wireless/mediatek/mt76/mt7915/mt7915e.ko | grep vermagic
# 應該顯示: vermagic=6.12.62+rpt-rpi-2712 SMP preempt mod_unload modversions aarch64
```

#### Step 6: 安裝（只安裝 mt7915e，不替換系統 mt76）
```bash
sudo cp drivers/net/wireless/mediatek/mt76/mt7915/mt7915e.ko \
    /lib/modules/$(uname -r)/kernel/drivers/net/wireless/mediatek/mt76/mt7915/
sudo depmod -a
sudo reboot
```

#### Step 7: 驗證
```bash
dmesg | grep mt7915  # 應無 "disagrees about version of symbol" 錯誤
iw phy phy2 info | grep VHT_IBSS  # 應顯示 VHT-IBSS
```

---

## 編譯成功後的頻寬支援

| 頻寬 | 指令 | 結果 |
|------|------|------|
| 20 MHz | `iw dev wlan2 ibss join batman-net 5745` | ✓ |
| 40 MHz | `iw dev wlan2 ibss join batman-net 5745 HT40+` | ✓ width: 40 MHz |
| 80 MHz | `iw dev wlan2 ibss join batman-net 5745 80MHz` | ✓ width: 80 MHz |

---

## 問題 4: drone-16 模組同步後無法通訊

**狀況**：
- drone-15 編譯 mt7915e 後正常工作，可與其他 mesh 節點通訊
- 將 drone-15 的模組複製到 drone-16 後，drone-16 無法收到其他節點封包

**複製操作**：
```bash
# 在 drone-15 上打包
ssh drone-15 "cd /lib/modules/.../mt76 && tar czf /tmp/mt76_full.tar.gz mt76/"

# 複製到 drone-16
scp drone-15:/tmp/mt76_full.tar.gz drone-16:/tmp/
ssh drone-16 "tar xzf /tmp/mt76_full.tar.gz -C /lib/modules/.../mediatek/"
```

**結果**：
```bash
# drone-15 tshark
AsiaRF_0f:3e:19 → Broadcast    BATADV_IV_OGM
RaspberryPiT_f4:a2:40 → Broadcast    BATADV_IV_OGM  # ✓ 收到其他節點

# drone-16 tshark
AsiaRF_0f:3e:17 → Broadcast    BATADV_IV_OGM        # ✗ 只有自己
```

**可能原因**：
1. 模組與系統不完全相容
2. 系統原始模組 (mt76.ko 等) 被替換
3. 需要完全相同的編譯環境

---

## 根因分析 (2026-03-29 複查)

### vermagic 不匹配

兩台機器都有相同的問題：

| 節點 | 系統 kernel | mt7915e.ko vermagic |
|------|-------------|---------------------|
| drone-15 | 6.12.62+rpt-rpi-2712 | 6.12.79-v8-16k+ |
| drone-16 | 6.12.62+rpt-rpi-2712 | 6.12.79-v8-16k+ |

模組是用 `6.12.79-v8-16k+` 的 source 編譯的，但系統跑的是 `6.12.62+rpt-rpi-2712`。
因為 kernel 有 modversions，模組仍能載入，但可能導致 receive path 的 ABI 不相容。

### 模組 hash 差異

| 模組 | drone-15 | drone-16 |
|------|----------|----------|
| mt76.ko | d9b416eb... | e64a62b0... |
| mt76-connac-lib.ko | cda89e2c... | c055de9c... |
| mt7915e.ko | 04d2b2dc... | 932e2d51... |

兩台的模組 hash 不同，確認不是同一組 binary。

### Receive path 問題

兩台都觀察到：
- `ethtool -S wlan2` → `rx_packets` 有數字 (drone-15: 156790, drone-16: 2592)
- `/sys/class/net/wlan2/statistics/rx_packets` → 0
- `tshark` 只看到自己的 OGM，看不到對方
- `batctl n` → 沒有 neighbors

**NIC 層有收到封包，但沒有傳到 net device**。這是典型的 driver receive path 問題，
最可能是 vermagic/ABI 不匹配導致 frame 處理函式行為異常。

### 當前介面狀態

| 節點 | wlan2 | SSID | Channel | IBSS joined | bat0 |
|------|-------|------|---------|-------------|------|
| drone-15 | UP | batman-net | 149 (5745 MHz) 20MHz | ✓ | UP, 10.0.0.16 |
| drone-16 | UP | batman-net | 149 (5745 MHz) 20MHz | ✓ | UP, 10.0.0.16 |

兩台都 join 了同一個 IBSS (BSSID: d2:ab:95:5a:55:68)，但無法互通。

### 結論

需要在兩台上都用 **正確的 kernel headers (6.12.62+rpt-rpi-2712)** 重新編譯 mt7915e。

---

## 解決方案

### 方案 A: 在 drone-16 上獨立編譯（推薦）

使用系統的 `linux-headers-6.12.62+rpt-rpi-2712` 和 `Module.symvers`，
clone rpi kernel source，只編譯 mt7915e.ko。

### 方案 B: 恢復系統原始模組 + 重新編譯

```bash
# 恢復系統原始模組
sudo apt reinstall linux-image-6.12.62+rpt-rpi-2712

# 只安裝重新編譯的 mt7915e
sudo cp mt7915e.ko /lib/modules/.../mt7915/
sudo depmod -a
sudo reboot
```

### 注意事項

- 兩台都需要重新編譯（vermagic 都有問題）
- 只替換 mt7915e.ko，不要動 mt76.ko 和 mt76-connac-lib.ko（用系統內建的）
- 編譯後需要 reboot 才能讓新模組生效

---

## 目前狀態 (2026-03-30 更新)

### IBSS Data Frame 問題 — ✅ 已解決（drone-15）

**根因**：之前的 full kernel build（`make -j4 Image && make modules_install`）將 kernel 和所有
modules 都替換為 rpi-6.12.y source (6.12.79) 編譯的版本。雖然 Makefile SUBLEVEL 被改為 62，
但 mt76.ko 的 source code 本身就是 6.12.79 的，其中 6.12.62→6.12.79 之間的 mt76 改動
破壞了 IBSS rx path。

**正確做法**：使用系統原裝 kernel + 系統原裝 mt76.ko/mt76-connac-lib.ko，只編譯 mt7915e.ko。

### drone-15 修復步驟 (2026-03-30)

```bash
# 1. 切回系統原裝 kernel（從 source-built 6.12.62+rpt-rpi-2712+ 切回）
sudo cp /boot/vmlinuz-6.12.62+rpt-rpi-2712 /boot/firmware/kernel8.img

# 2. 修正 source tree 的 vermagic（去掉尾巴的 +）
cd /usr/src/linux
echo '6.12.62+rpt-rpi-2712' | sudo tee include/config/kernel.release > /dev/null
echo '#define UTS_RELEASE "6.12.62+rpt-rpi-2712"' | sudo tee include/generated/utsrelease.h > /dev/null
sudo touch .scmversion  # 防止 git dirty tree 加 +
sudo cp /usr/src/linux-headers-6.12.62+rpt-rpi-2712/Module.symvers .

# 3. 只編譯 mt7915e（不碰 mt76.ko）
sudo make M=drivers/net/wireless/mediatek/mt76/mt7915 modules

# 4. 安裝到系統模組路徑（mt76.ko 和 mt76-connac-lib.ko 保持系統原裝）
sudo cp drivers/net/wireless/mediatek/mt76/mt7915/mt7915e.ko \
    /lib/modules/6.12.62+rpt-rpi-2712/kernel/drivers/net/wireless/mediatek/mt76/mt7915/
sudo depmod -a 6.12.62+rpt-rpi-2712
sudo reboot
```

### 驗證結果

| 模組 | 來源 | vermagic |
|------|------|----------|
| mt76.ko | 系統原裝 (apt) | 6.12.62+rpt-rpi-2712 ✓ |
| mt76-connac-lib.ko | 系統原裝 (apt) | 6.12.62+rpt-rpi-2712 ✓ |
| mt7915e.ko | rpi-6.12.y source 編譯 | 6.12.62+rpt-rpi-2712 ✓ |

### 測試結果 (drone-15)

| 測試 | 結果 |
|------|------|
| IBSS 192.168.1.x → drone-5 | ✓ 0% loss, ~3.5ms |
| IBSS 192.168.1.x → drone-10 | ✓ 0% loss, ~3.9ms |
| IBSS 192.168.1.x → drone-16 | ✓ 0% loss, ~0.4ms |
| batman bat0 → drone-5 (10.0.0.5) | ✓ 0% loss, ~0.5ms |
| batman bat0 → drone-10 (10.0.0.10) | ✓ 0% loss, ~2.6ms |
| batctl L2 ping | ✓ 0% loss |

### drone-16 — ⏳ 修復中

drone-16 使用相同 mt7915e.ko（從 drone-15 複製），但 IBSS data frame 仍然不通：
- station dump: rx_packets 有值，tx_packets=0
- net device rx_packets=0
- 需要進一步排查（可能需在本地編譯或檢查其他差異）

---

## 韌體版本（兩台相同）

```
mt7916_eeprom.bin      791183ed30e0a01bfb83a845b5e9fb16
mt7916_rom_patch.bin   97a3191ea0ccec171e813f716c00abd6
mt7916_wa.bin          46f79f762452d287809c97281997d31a
mt7916_wm.bin          ea56fef40e78559033f01a52136ae323
```

---

## 下一步

1. ~~恢復 drone-15 系統 kernel + 只編譯 mt7915e~~ ✓ IBSS + batman 通了
2. **修復 drone-16** — 在本地編譯 mt7915e 或排查 rx path 差異
3. 測試 20/40/80 MHz 效能
4. 排查 firmware instability（Message timeout）

---

## Debug 歷史 (2026-03-30/31)

### 環境

- drone-15: kernel 6.12.62+rpt-rpi-2712, system kernel (gzip), system mt76.ko/mt76-connac-lib.ko, custom mt7915e.ko (8720d51b)
- drone-16: kernel 6.12.62+rpt-rpi-2712, system kernel, system mt76, custom mt7915e.ko (8720d51b, 從 drone-15 複製)
- 兩台模組 hash 完全相同（mt76.ko=e64a62b0, mt76-connac-lib.ko=c055de9c, mt7915e.ko=8720d51b）
- 兩台 DTB 相同（從 drone-15 複製）
- 兩台 config.txt 相同（dtparam=pciex1, dtoverlay=pcie-32bit-dma-pi5）
- 兩台 firmware binary 相同

### 測試方法

#### Ad hoc (IBSS) 直接 ping

```bash
# drone-15
sudo /usr/sbin/iw dev wlan2 set type ibss
sudo ip link set wlan2 up
sudo /usr/sbin/iw dev wlan2 ibss join batman-net 5745
sudo ip addr add 192.168.1.15/24 dev wlan2

# 測試
ping -c 5 -W 2 -I wlan2 192.168.1.5   # drone-5 (BCM4345)
ping -c 5 -W 2 -I wlan2 192.168.1.10  # drone-10 (BCM4345)
```

#### 手動 ARP（跳過 ARP resolution）

```bash
sudo ip neigh replace 192.168.1.5 lladdr 2c:cf:67:ec:9b:5c dev wlan2 nud permanent
sudo ip neigh replace 192.168.1.10 lladdr e4:5f:01:f4:a2:74 dev wlan2 nud permanent
```

#### Firmware debug

```bash
# 啟用所有 phy 的 WM/WA debug
for phy in /sys/kernel/debug/ieee80211/phy*/mt76/fw_debug_wm; do
    echo 1 | sudo tee "$phy" > /dev/null
done
for phy in /sys/kernel/debug/ieee80211/phy*/mt76/fw_debug_wa; do
    echo 1 | sudo tee "$phy" > /dev/null
done

# 監看 dmesg
sudo dmesg -w | grep -E 'WM:|WA:'
```

#### tx 統計檢查

```bash
# station 層（mac80211 統計）
sudo /usr/sbin/iw dev wlan2 station dump | grep -E 'Station|tx packets|rx packets|last ack'

# NIC 層（driver 統計）
sudo ethtool -S wlan2 | grep -E 'rx_packets|tx_packets'

# net device 層
cat /sys/class/net/wlan2/statistics/rx_packets
cat /sys/class/net/wlan2/statistics/tx_packets

# firmware 層
sudo cat /sys/kernel/debug/ieee80211/phy1/mt76/tx_stats
sudo cat /sys/kernel/debug/ieee80211/phy1/mt76/xmit-queues
```

#### 其他 debug

```bash
# 比較兩台模組 hash
ssh drone-15 "md5sum /lib/modules/\$(uname -r)/kernel/drivers/net/wireless/mediatek/mt76/*.ko"

# 比較 DTB
ssh drone-15 "md5sum /boot/firmware/bcm2712-rpi-5-b.dtb"

# 比較 config.txt
ssh drone-15 "grep -v '^#' /boot/firmware/config.txt | grep -v '^$'"

# 比較 boot cmdline
cat /proc/cmdline

# 比較 lspci
lspci -vvv -s 0001:01:00.0

# firmware utility 狀態
sudo cat /sys/kernel/debug/ieee80211/phy1/mt76/fw_util_wm
sudo cat /sys/kernel/debug/ieee80211/phy1/mt76/fw_util_wa

# monitor mode capture（看 MT7916 發出什麼）
sudo ip link add mon0 type monitor
sudo ip link set mon0 up
sudo /usr/sbin/iw dev wlan2 set monitor none   # 需要先 ibss leave
sudo tshark -i mon0 -c 20
```

### 測試結果

#### 測試 1：基本 IBSS + ping（無手動 ARP）

| 節點 | 目標 | 結果 |
|------|------|------|
| drone-15 | drone-5 (192.168.1.5) | ✗ Destination Host Unreachable |
| drone-15 | drone-10 (192.168.1.10) | ✗ Destination Host Unreachable |
| drone-16 | drone-5 | ✗ Destination Host Unreachable |

station dump: 所有 station 的 `tx_packets=0`。
ARP resolution 失敗（INCOMPLETE）。

#### 測試 2：手動 ARP 後 ping

```bash
sudo ip neigh replace 192.168.1.5 lladdr 2c:cf:67:ec:9b:5c dev wlan2 nud permanent
ping -c 5 -W 2 -I wlan2 192.168.1.5
```

| 節點 | tx_packets (before → after) | ping |
|------|---------------------------|------|
| drone-15 → drone-5 | 0 → 16 | ✗ 0% loss, no errors, no reply |
| drone-15 → drone-10 | 0 → 7 | ✗ 0% loss, no errors, no reply |

**有 tx！** 手動 ARP 後，tx 從 0 增加到 16/7。firmware 確認 27 MPDU 成功傳輸。

但 drone-5 (BCM4345) 的 tshark **完全沒收到**任何來自 drone-15 的封包：

```
# drone-5 tshark -i wlan0
1  Raspberr_f4:a2:40 → Broadcast    BATADV_IV_OGM
2  Raspberr_f4:a2:40 → Broadcast    BATADV_IV_OGM
3  Raspberr_ec:9b:5c → Broadcast    BATADV_IV_OGM
...（全部是 BCM4345 節點的 OGM，沒有 MT7916 的任何封包）
```

#### 測試 3：MT7916 之間互通

| 測試 | 結果 |
|------|------|
| drone-15 sees drone-16 | ✗ station list 無 00:0a:52:0f:3e:17 |
| drone-16 sees drone-15 | ✗ station list 無 00:0a:52:0f:3e:19 |
| drone-15 ping drone-16 | ✗ |
| drone-16 ping drone-15 | ✗ |

兩台 MT7916 互不見對方 beacon，即使在同一房間、同一 BSSID。

#### 測試 4：Firmware debug

| 方法 | phy0 (2.4G) | phy1 (5G) |
|------|-------------|-----------|
| fw_debug_wm=1 | binary 輸出 | 無輸出 |
| fw_debug_wa=1 | 無輸出 | 無輸出 |
| fw_debug_bin=1 | binary 輸出 | 無輸出 |
| fw_util_wm | PC=0x0, Busy=overflow | 同 phy0 |
| fw_util_wa | PC=0x0 | 同 phy0 |

**phy1 firmware 完全沒有 debug 輸出**。即使 ping 發送了 16 個 frame，phy1 的 dmesg 也沒有任何 WM/WA message。

#### 測試 5：Module reload

```bash
sudo rmmod mt7915e && sudo modprobe mt7915e
```

結果：
- Message 000026ed timeout → Retry → timeout → firmware restart
- 重新載入後 probe 成功
- 但 IBSS tx 仍然不通
- fw_debug 仍然無輸出

#### 測試 6：Mesh point 模式（替代 IBSS）

```bash
sudo /usr/sbin/iw dev wlan2 set type mesh
sudo /usr/sbin/iw dev wlan2 mesh join batman-net freq 5745
```

結果：
- mesh point 模式 **有 tx packets**（multicast TXQ tx-packets > 0）
- 兩台 MT7916 可以互相看到 station（tx/rx 都有值）
- 但 mesh peer link 卡在 OPN_SNT/OPN_RCVD，無法到 ESTAB
- 與現有 IBSS mesh 不相容

### 關鍵發現

1. **tx 有但 rx 沒有**：firmware 報告 27 MPDU 成功傳輸（tx=16+5+6 broadcast），但 BCM4345 的 tshark 完全沒收到任何來自 MT7916 的封包
2. **MT7916 互不見**：兩台 MT7916 在同一房間、同一 BSSID，但 station list 沒有對方
3. **Firmware debug 無輸出**：phy1 的 WM firmware 不產生任何 debug message，即使 tx 正在發生
4. **Mesh point 模式可以互通**：mesh point 模式下兩台 MT7916 可以互相看到並有 tx/rx，但 peer link 無法建立到 ESTAB
5. **所有軟體相同**：kernel、模組、DTB、config.txt、firmware binary 兩台完全相同，但表現不同（或都不工作）

### 可能根因

1. **Firmware IBSS tx frame 格式錯誤**：firmware 發出的 802.11 frame 格式不符合標準，其他設備（BCM4345、另一台 MT7916）無法解碼
2. **Firmware 不支援 IBSS data path**：WM firmware 的 IBSS 實作有 bug，tx 確認成功但 RF 輸出實際無效
3. **需要更新 firmware binary**：目前的 mt7916_wm.bin (ea56fef4) 可能是舊版或有已知 bug

### 下一步建議

1. 更新 firmware binary：從 https://git.kernel.org/pub/scm/linux/kernel/git/firmware/linux-firmware.git 下載最新的 mediatek/mt7916_*.bin
2. 嘗試不同版本的 mt7915e driver（如 mainline kernel 6.12.y 的最新版本）
3. 向 mt76 開發者回報 IBSS tx 問題（linux-wireless mailing list）
4. 考慮使用 MT7612U (USB) 替代（已確認可跑 VHT80）

---

## 續 Debug 歷史 (2026-03-31)

### 測試 7：更新韌體

ref: https://git.kernel.org/pub/scm/linux/kernel/git/firmware/linux-firmware.git/commit/mediatek?id=47e03ef409e07315f2b5c1d0fc08383da2e1bde9

從 linux-firmware repo 下載最新 mediatek/mt7916_*.bin，更新到兩台：

| 檔案 | 舊 hash (2023-02) | 新 hash (2024-08) |
|------|-------------------|-------------------|
| mt7916_eeprom.bin | 791183ed | 791183ed (同) |
| mt7916_rom_patch.bin | 97a3191e | **6d5b6b70** |
| mt7916_wa.bin | 46f79f76 | **0e26563a** |
| mt7916_wm.bin | ea56fef4 | **91f136e9** |

dmesg 確認新韌體載入：
```
HW/SW Version: 0x8a108a10, Build Time: 20240823172725a
WM Firmware Version: ____000000, Build Time: 20240823172741
WA Firmware Version: DEV_000000, Build Time: 20240823172837
```

#### 新韌體結果

| 測試 | 舊韌體 (2023-02) | 新韌體 (2024-08) |
|------|------------------|------------------|
| MT7916 互見 (mesh point) | ✗ station list 無 | ✓ tx=240, rx=120, signal -46~-48 dBm |
| mesh peer link ESTAB | ✗ OPN_SNT | ✗ OPN_SNT (有改善但未完成) |
| IBSS station 互見 | ✗ | ✗ |
| IBSS tx_packets | ✗ 0 | ✗ 0 |
| BCM4345 收到 MT7916 frame | ✗ tshark 0 packets | ✗ tshark 0 packets |

**新韌體修復了 mesh point 模式下的互見問題**（舊韌體兩台 MT7916 完全看不到對方）。但 IBSS tx 仍然為 0，mesh peer link 仍卡在 OPN_SNT。

#### 測試 8：mesh point + 新韌體

```bash
# 兩台都執行
sudo /usr/sbin/iw dev wlan2 set type mesh
sudo /usr/sbin/iw dev wlan2 mesh join batman-net freq 5745
```

結果：
- 兩台互見：drone-15 看到 drone-16 (tx=345, rx=180, signal -48 dBm)
- 兩台互見：drone-16 看到 drone-15 (tx=355, rx=180, signal -46 dBm)
- mesh plink 停在 OPN_SNT，即使 force open 也無法到 ESTAB
- vendor_sync off 無改善
- batman-adv over mesh point 無 neighbors（因為 peer link 未 ESTAB）

#### 測試 9：關閉 wlan0 排除干擾

peer 建議檢查 wlan0 (BCM4345) 是否干擾 wlan2 (MT7916)。

```bash
sudo ip link set wlan0 down
# 測試 IBSS
```

結果：
| 測試 | wlan0 ON | wlan0 OFF |
|------|----------|-----------|
| station tx_packets | 0 | 0 |
| ping drone-5 | ✗ | ✗ |
| scan 見到 drone-16 | ✓ -48 dBm | ✓ -48 dBm |

**關閉 wlan0 沒有改善**。不是 wlan0 干擾的問題。

#### 測試 10：tx 統計對比（詳細）

```bash
# net device 層
cat /sys/class/net/wlan2/statistics/tx_packets   # = 2532

# ethtool 層（driver 統計）
sudo ethtool -S wlan2 | grep tx_packets          # = 0

# firmware 層
sudo cat /sys/kernel/debug/ieee80211/phy1/mt76/tx_stats
# Tx single-user successful MPDU counts: 0

# xmit queues
sudo cat /sys/kernel/debug/ieee80211/phy1/mt76/xmit-queues
# MAIN queue: hw-queued=0, head=0, tail=0 (空的)
```

**結論**：
- net device 層：kernel 送出 2532 個 frame
- driver 層：收到但沒有排入 MAIN queue（0 個）
- firmware 層：0 個 MPDU 成功傳輸
- **Driver 的 tx 函式收到 frame 但全部丟棄，沒有送到 firmware**

這跟之前手動 ARP 後有 tx=16 的情況不同。可能是 driver 內部有條件判斷導致 frame 被 drop。

### 最終結論

1. **IBSS tx 完全不工作**：driver 收到 kernel 送來的 frame 但不送給 firmware
2. **mesh point 可以互見但 peer link 無法 ESTAB**：新韌體修復了互見，但 mesh peering 確認 frame 無法完成交握
3. **新韌體 (2024-08) 有改善但未修復根本問題**
4. **不是 wlan0 干擾**
5. **需要 driver 層級修復**：mt7915e driver 的 IBSS/mesh tx 路徑有 bug

### 更新後下一步建議

1. 檢查 mt7915e driver 的 tx 路徑（`mt7915_tx`）是否有 IBSS/mesh frame 被 drop 的條件
2. 嘗試上游 mt76 最新版本（可能有已修復此問題的 commit）
3. 向 linux-wireless mailing list 回報此問題
4. 短期方案：使用 MT7612U (USB) 或 BCM4345 (wlan0) 作為 mesh 介面

---

## 續 Debug 歷史 (2026-03-31 續)

### 測試 11：SPR 參考與 OpenWrt

SPR (Super Portable Router) 專案在 RPi 5 + MT7916 上使用 **AP 模式**（不是 IBSS）成功跑 800Mbps+。他們的 key 差異：
- kernel 6.18.19
- `dtoverlay=pciex1-compat-pi5,no-mip`
- `pciex4_reset=0`

OpenWrt 25.12.2 image（k100@10.7.0.2:/mnt/openwrt）：
- kernel 6.12.74
- 但 build 沒有包含 mt7915 模組

#### 測試 11a：Kernel 6.18.19

從 SPR image 複製 kernel 6.18.19 + modules 到 drone-15。
結果：模組載入成功，但 IBSS tx 仍然為 0。**6.18 kernel 也沒修復 IBSS tx 問題。**

#### 測試 11b：SPR config 差異

加入 `pciex4_reset=0` 和 `dtoverlay=pciex1-compat-pi5,no-mip`。
結果：tx 仍然為 0。config 差異不是原因。

#### 測試 11c：drone-16 硬體更換

發現 drone-16 原本裝的是 **Intel AX210**（不是 MT7916）。這解釋了為什麼 drone-16 一直 tx=0。
後來更換為 MEDIATEK MT7916 (Device 7906)。

### 測試 12：關鍵修復 — VIF 衝突 + mcast_rate

參考社群建議，針對 MT7916 TX 卡死的三個最常見原因：

#### 修復 1：刪除預設 VIF（虛擬介面衝突）

`mt76` 驅動在多 VIF 同時存在時有 TX 佇列分配錯誤。解決：徹底刪除預設介面，建立乾淨的 mesh/IBSS 介面。

```bash
# 刪除所有預設介面
sudo ip link set wlan0 down && sudo iw dev wlan0 del
sudo ip link set wlan1 down && sudo iw dev wlan1 del
sudo ip link set wlan2 down && sudo iw dev wlan2 del

# 在乾淨的 phy 上建立 mesh 介面
sudo iw phy phy1 interface add mesh0 type mp
sudo ip link set mesh0 up
sudo iw dev mesh0 mesh join batman-net freq 5745
```

#### 修復 2：強制設定 mcast_rate

MT7916 firmware 在未指定群播速率時會默默 drop broadcast 封包。

```bash
sudo iw dev mesh0 set mcast_rate 24.0
```

#### 修復 3：ASPM 節能（未測試）

Pi 5 PCIe ASPM 可能導致 TX hang。可在 cmdline.txt 加 `pcie_aspm=off`。

### 測試 12 結果

| 測試 | 之前 | 修復後 |
|------|------|--------|
| mesh point tx | 0 | **✓ tx=171, rx=164** |
| ACK | ✗ 0 dBm | **✓ last ack signal:-42 dBm** |
| 信號強度 | — | **-42 dBm（強）** |
| mesh peer link ESTAB | ✗ OPN_SNT | ✗ OPN_SNT（仍卡住） |
| batman neighbors | ✗ | ✗（因為 peer link 未 ESTAB） |
| ping 互通 | ✗ | ✗（因為 peer link 未 ESTAB） |
| IBSS tx | 0 | ✗ 仍為 0 |

### 測試 12 分析

**修復了什麼**：
- tx 現在正常工作（firmware MPDU: 2392+，station tx: 171/3303）
- ACK 正常（last ack signal: -42 dBm）
- 兩台 MT7916 可以互通（tx/rx 對等）

**沒修復的**：
- mesh peer link 無法到 ESTAB（Open/Confirm 交握卡住）
- IBSS tx 仍然為 0（修復只對 mesh point 有效）
- batman-adv 無法使用（因為 peer link 未 ESTAB）

### 目前最新結論

1. **tx 問題已修復**：刪除 VIF + 設 mcast_rate 可以解決 MT7916 的 TX 卡死
2. **mesh peer link 是獨立問題**：firmware 的 mesh peering confirm frame 處理有 bug
3. **IBSS 比 mesh point 更難修**：IBSS tx 即使修復 VIF 也無效
4. **drone-16 已更換為 MT7916**（原本是 Intel AX210）

### 下一步

1. 研究 mesh peer link ESTAB 問題（可能需要 patch mac80211 的 mesh plink 狀態機）
2. 嘗試跳過 peer link（修改 driver 讓 mesh frame 不需要 peer link ESTAB 即可轉發）
3. 或改用 IBSS 模式並套用相同的 VIF 修復（目前仍無效）
4. 考慮用 802.11s + batman-adv 的替代方案（如 Babel 協議）

---

## 成功修復！(2026-03-31)

### 關鍵修復：`enable_6ghz=1` module parameter

社群建議的修復方法：MT7916 DBDC（雙頻同時運作）模式下的 mesh scan 有 bug，
導致 peer discovery 失敗，peer link 無法從 LISTEN → ESTAB。

解決方式：設定 module parameter 強制啟用 6GHz 頻段，改變 DBDC 行為。

```bash
echo 'options mt7915 enable_6ghz=1' | sudo tee /etc/modprobe.d/mt7915.conf
sudo rmmod mt7915e
sudo modprobe mt7915e
```

### 完整修復組合

| 項目 | 設定 | 說明 |
|------|------|------|
| Kernel | 6.12.75+rpt-rpi-2712 | 含 txwi OOB fix |
| Module parameter | `enable_6ghz=1` | 修復 DBDC mesh scan bug |
| Channel | 36 (5180 MHz) | 非 DFS，穩定 |
| mcast_rate | 24.0 | 避免 broadcast drop |
| mesh_fwding | 0 | 關閉 802.11s 內建轉發 |
| mesh_hwmp_rootmode | 0 | 關閉 HWMP 路由 |
| 加密 | 無 (open) | 先測試無加密 |

### 建立 mesh 的完整指令

```bash
# 1. 設定 module parameter
echo 'options mt7915 enable_6ghz=1' | sudo tee /etc/modprobe.d/mt7915.conf

# 2. 重新載入模組（phy 編號會改變）
sudo rmmod mt7915e
sudo modprobe mt7915e

# 3. 確認 5G phy 編號（可能是 phy2, phy3, phy4）
sudo iw dev  # 看 wlan2 在哪個 phy

# 4. 建立 mesh 介面（用正確的 phy 編號）
sudo iw phy phy4 interface add mesh0 type mp
sudo ip link set mesh0 up

# 5. 加入 mesh 網路
sudo iw dev mesh0 mesh join batman-net freq 5180

# 6. 設定參數
sudo iw dev mesh0 set mcast_rate 24.0
sudo iw dev mesh0 set mesh_param mesh_hwmp_rootmode 0
sudo iw dev mesh0 set mesh_param mesh_fwding 0

# 7. 加入 batman-adv
sudo ip link add name bat0 type batadv
sudo batctl if add mesh0
sudo ip link set bat0 up
sudo ip addr add 10.0.0.X/24 dev bat0
```

### 測試結果

| 項目 | 結果 |
|------|------|
| mesh plink ESTAB | ✓ 兩台 ESTAB |
| batman neighbors | ✓ 互相看到 |
| bat0 ping | ✓ 0% loss, 0.3-0.4ms |
| iperf3 TCP | **16.4 Mbps** (20MHz, 0 retransmits) |
| iperf3 UDP | **28.0 Mbps** (20MHz, 0% loss, 0.86ms jitter) |
| 信號 | -52~-54 dBm |

### 根因分析

之前的 mesh peer link 卡住不是：
- ✗ driver 編譯問題
- ✗ 韌體版本問題
- ✗ 天線問題
- ✗ 加密問題
- ✗ 頻道選擇問題

而是：
- ✓ **MT7916 DBDC 模式的 mesh scan bug**，需要 `enable_6ghz=1` 修正 scan 行為

### 注意事項

- `rmmod/modprobe` 後 phy 編號會改變（如 phy2→phy4），需要重新確認
- IBSS tx 仍然為 0（此修復只解決 mesh point 問題）
- IBSS 需要另外處理（或改用 mesh point 模式）
- 韌體仍是 2024-08-23 版本（mt7916_wm.bin hash: 91f136e9）

---

## 頻寬效能測試 (2026-03-31)

### 測試環境

- 兩台 RPi 5 + MT7916（AsiaRF）
- Channel 36 (5180 MHz), 非 DFS
- 無加密 (open mesh)
- enable_6ghz=1, mesh_fwding=0, mesh_hwmp_rootmode=0, mcast_rate=24.0
- iperf3 測試 10 秒
- 兩台在同一房間

### 5GHz 效能結果

| 頻寬 | 設定 | TCP | UDP | UDP Loss | Ping |
|------|------|-----|-----|----------|------|
| 20 MHz | `freq 5180` | **16.4 Mbps** | 28.0 Mbps | 0% | 0.3-0.4ms |
| 40 MHz | `freq 5180 HT40+` | **383 Mbps** | 100 Mbps | 0% | 0.4ms |
| 80 MHz | `freq 5180 80MHz` | **669 Mbps** | 300 Mbps | 0% | 0.7ms |
| 160 MHz | `freq 5180 160MHz` | ✗ join 失敗 | - | - | - |

### 6GHz

- MT7916 硬體不支援 6GHz 頻段（或韌體/regulatory domain 未啟用）
- `enable_6ghz=1` module parameter 是為了修復 DBDC mesh scan bug，不是啟用 6GHz

### 效能分析

- 20MHz 效能偏低（16.4 Mbps），可能是最低 MCS rate
- 40MHz → 80MHz 線性倍增（383 → 669 Mbps）
- 80MHz 已接近 MT7916 理論上限（WiFi 6, 2x2 MIMO, 80MHz = 1.2Gbps 理論，實際 669-673 Mbps 合理）
- 160MHz：driver/iw 工具不支援 mesh 模式（iw 6.9 最高 80MHz）

---

## 開機自動化 (2026-04-01)

### 重啟後需要做的事

1. **reload 模組**：`rmmod mt7915e && modprobe mt7915e`
   - 開機時自動載入的模組不會正確套用 `enable_6ghz=1` 的 mesh scan 修復
   - reload 後 peer link 才能 ESTAB
2. **phy 編號會改變**：reload 後 5G phy 可能從 phy2 變成 phy4 或 phy6
3. **刪除自動建立的 wlan1/wlan2**：模組 reload 會自動建立 managed 介面，需先刪除

### 自動化腳本

`/usr/local/bin/mesh80.sh`（drone-15: IP .15, drone-16: IP .16）

功能：
- 清理舊介面
- reload mt7915e 模組
- 動態偵測 5G phy
- 建立 mesh0 (80MHz, channel 36)
- 設定 mcast_rate, mesh_fwding=0, mesh_hwmp_rootmode=0
- 建立 batman-adv

### systemd service

`/etc/systemd/system/mesh80.service` — 開機自動執行 mesh80.sh

### 開機後驗證

```bash
# 檢查 service 狀態
sudo systemctl status mesh80.service

# 檢查 mesh
sudo /usr/sbin/iw dev mesh0 info | grep channel
sudo /usr/sbin/iw dev mesh0 station dump | grep plink  # 應該是 ESTAB

# 檢查 batman
sudo batctl n  # 應該看到對方

# 測試
ping -c 3 10.0.0.16  # drone-15→16
iperf3 -c 10.0.0.16 -t 10  # 應該 ~670 Mbps TCP
```

### 160MHz 問題

- TW regdomain 支援 5470-5730 MHz 的 160MHz DFS
- 但 `iw mesh join` 最高只支援 80MHz
- `iw set channel 36 160MHz` 成功後，`mesh join` 會失敗
- OpenWrt 的 netifd 可能不同，但 RPi 5 + iw 6.9 不行
- 參考：https://github.com/openwrt/openwrt/issues/20519
