# NFTables Filter Issue - 2026-03-13

## 目标

使用 nftables ingress hook 强制 batman-adv mesh 走最长路径：

```
local → drone-16 → drone-5 → drone-10 → drone-11 → drone-15 → local
```

## MAC 地址

| 节点 | wlan0 MAC | bat0 IP |
|------|-----------|----------|
| local | 80:19:34:c6:a7:7d (wlp3s0) | 10.0.0.87 |
| drone-16 | 2c:cf:67:de:45:74 | 10.0.0.16 |
| drone-5 | 2c:cf:67:ec:9b:5c | 10.0.0.5 |
| drone-10 | e4:5f:01:f4:a2:74 | 10.0.0.10 |
| drone-11 | e4:5f:01:f4:a2:40 | 10.0.0.11 |
| drone-15 | (未确认) | 10.0.0.15 |

## 测试过程

### 1. 初始 nftables 规则

在每个节点上设置 ingress hook filter：

```bash
# drone-5: 只允许 drone-10
sudo nft add table netdev bat_filter
sudo nft add chain netdev bat_filter input { type filter hook ingress device wlan0 priority -1000; policy accept; }
sudo nft add rule netdev bat_filter input ether saddr 2c:cf:67:ec:9b:5c accept  # 自己
sudo nft add rule netdev bat_filter input ether saddr e4:5f:01:f4:a2:74 accept  # drone-10
sudo nft add rule netdev bat_filter input ether saddr ff:ff:ff:ff:ff:ff accept  # 广播
sudo nft add rule netdev bat_filter input drop

# drone-10: 只允许 drone-11
sudo nft add rule netdev bat_filter input ether saddr e4:5f:01:f4:a2:74 accept  # 自己
sudo nft add rule netdev bat_filter input ether saddr e4:5f:01:f4:a2:40 accept  # drone-11
sudo nft add rule netdev bat_filter input ether saddr ff:ff:ff:ff:ff:ff accept
sudo nft add rule netdev bat_filter input drop
```

### 2. 问题

设置规则后，所有 batman-adv 邻居消失，mesh 完全断开。

### 3. 验证尝试

检查规则计数器：

```bash
sudo nft list ruleset

table netdev bat_filter {
    chain input {
        type filter hook ingress device "wlan0" priority -1000; policy accept;
        ether saddr 2c:cf:67:ec:9b:5c accept
        ether saddr e4:5f:01:f4:a2:74 accept
        ether saddr ff:ff:ff:ff:ff:ff accept
        drop
    }
}
```

**计数器显示 0 包被匹配**，说明流量根本没到达 nftables hook。

### 4. 推测原因

- batman-adv 使用协议 0x8930，可能在 802.11 驱动层直接转发，不过滤
- 或者 wlan0 作为 batman-adv 的 slave 接口，流量走了不同的路径
- 需要检查 batman-adv 是否支持 netfilter 过滤

### 5. 其他尝试

#### 5.1 ebtables

```bash
sudo ebtables -t filter -A INPUT -i wlan0 -p 0x8930 -j ACCEPT
sudo ebtables -t filter -A INPUT -i wlan0 -s e4:5f:01:f4:a2:74 -j ACCEPT
sudo ebtables -t filter -A INPUT -i wlan0 -s ff:ff:ff:ff:ff:ff -j ACCEPT
sudo ebtables -t filter -A INPUT -i wlan0 -j DROP
```

结果：计数器也是 0

#### 5.2 iptables mac filter

```bash
sudo iptables -A INPUT -i wlan0 -m mac --mac-source E4:5F:01:F4:A2:74 -j ACCEPT
sudo iptables -A INPUT -i wlan0 -j DROP
```

结果：计数器是 0

#### 5.3 TX Power

尝试降低发射功率让节点只能听到近的邻居：

```bash
sudo iw dev wlan0 set txpower fixed 10  # 0.1 dBm
```

结果：节点距离太近，仍然能互相听到（测试环境室内，三台设备距离 < 1米）

### 6. 当前状态

- mesh 连接正常，但无法强制多跳
- drone-15 无法连接（需要排查）
- 需要专家协助

### 7. 期望的解决方案

1. nftables/ebtables 如何正确过滤 batman-adv OGM 流量？
2. 是否需要在特定的 hook 点过滤？
3. batman-adv 是否有原生的邻居过滤机制？

## 参考信息

### batman-adv 协议

- 协议类型: 0x8930 (非 IPv4/IPv6)
- OGM (Originator Messages) 用于邻居发现和路由计算
- 广播发送，频率约 1 秒一次

### 环境

- Raspberry Pi 4B
- batman-adv 2024.2
- Ubuntu 22.04 / Raspberry Pi OS
- WiFi: 5GHz IBSS (ad-hoc mode)
