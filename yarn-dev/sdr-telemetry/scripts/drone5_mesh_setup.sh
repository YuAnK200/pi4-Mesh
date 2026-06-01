#!/bin/bash
# drone-5 MT7916 5G Mesh 設定腳本 (kernel 6.8)
# 2026-04-28 驗證成功

set -e

echo "=== 1. 停用 NetworkManager ==="
sudo systemctl stop NetworkManager
sudo systemctl disable NetworkManager

echo "=== 2. 設定 regulatory domain ==="
sudo iw reg set TW

echo "=== 3. 檢查 5GHz phy ==="
iw phy | grep -E "^Wiphy|5180"

echo "=== 4. 清理舊介面 ==="
sudo ip link set wlp1s0 down 2>/dev/null || true
sudo iw dev wlp1s0 del 2>/dev/null || true
sudo ip link set wlan1 down 2>/dev/null || true
sudo iw dev wlan1 del 2>/dev/null || true

echo "=== 5. 建立 mesh0 在 5GHz phy (phy1) ==="
sudo iw phy phy1 interface add mesh0 type mp
sudo ip link set mesh0 up

echo "=== 6. mesh join (指定 freq 5180) ==="
sudo iw dev mesh0 mesh join batman-net freq 5180

echo "=== 7. 確認 mesh0 狀態 ==="
iw dev mesh0 info | grep -E "type|channel|ssid"

echo "=== 8. 設定 batman-adv ==="
sudo modprobe batman-adv
sudo batctl if add mesh0
sudo ip addr add 10.0.0.5/24 dev bat0
sudo ip link set bat0 up

echo "=== 9. 確認 bat0 ==="
ip addr show bat0 | grep -E "inet|link"

echo "=== 10. 等待 OGM 收斂 (60秒) ==="
sleep 60

echo "=== 11. 檢查 neighbors ==="
sudo batctl n | head -10

echo "=== 12. 測試 ping ==="
ping -c 5 -W 2 10.0.0.15

echo "=== 完成！==="
echo "如需測試 iperf3:"
echo "  在 drone-15 啟動: iperf3 -s -D"
echo "  在 drone-5 執行: iperf3 -c 10.0.0.15 -t 10 -i 1"
