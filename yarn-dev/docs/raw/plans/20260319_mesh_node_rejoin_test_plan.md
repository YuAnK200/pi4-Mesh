# Mesh 節點重新加入測試規劃

## 🎯 測試目的
評估 Mesh 網路在節點 **離開（Leave）與重新加入（Join）** 時：
- 路由收斂速度
- 資料流恢復能力
- OGM interval 對整體效能的影響

---

## 🧪 測試拓樸與情境

### 1️⃣ 單一路徑（Single Path）

拓樸：
```
A — B — C
```

#### 情境 1：中繼節點離開與重加入（B）
- 建立資料流：A → C（持續傳輸，例如 iperf）
- 移除節點 B
- 重新啟動 B
- 記錄資料恢復時間 / 前端可見時間

**觀察重點**
- 路由是否快速重建
- 資料流是否自動恢復
- 收斂時間

---

#### 情境 2：終端節點離開與重加入（C）
- 建立資料流：A → C
- 移除節點 C
- 重新啟動 C
- 記錄資料恢復時間

**觀察重點**
- Session 是否中斷
- 是否需要重新建立連線（TCP/UDP差異）
- Mesh routing 恢復速度

---

### 2️⃣ 雙路徑（Multi Path / Backup Path）

拓樸：
```
     B
    / \
A —     — D
    \ /
     C
```

條件：
- Path1：A → B → D（主路徑，TQ較高）
- Path2：A → C → D（備援路徑，TQ較低）

---

#### 情境 1：主路徑失效（B 離開）
- 確認目前使用路徑為 A → B → D
- 移除節點 B
- 記錄切換至 A → C → D 所需時間

**觀察重點**
- Failover 時間
- 是否有封包中斷 / loss
- Throughput 變化

---

#### 情境 2：主路徑恢復（B 重新加入）
- B 重新加入 Mesh
- 觀察是否切回 A → B → D
- 記錄切回時間

**觀察重點**
- 是否自動回到最佳路徑（TQ 高）
- 切換過程是否造成中斷
- 是否有 routing oscillation

---

## ⚙️ 測試參數

### OGM Interval 設定
```
batctl it <time>
```

測試組合：
- 200 ms
- 500 ms
- 700 ms
- 1000 ms

---

## 📊 評估指標

### 1️⃣ 系統反應時間
- 節點 Join 後：
  - 前端可見時間 < 3 秒
  - 或資料流恢復時間 < 3 秒

---

### 2️⃣ Routing 變化紀錄

| time | event | OGM interval (ms) | throughput | TQ | nexthop |
|------|------|------------------|-----------|----|---------|
| t1 | node B leave | 200 | ↓ | - | switch |
| t2 | route updated | 200 | recover | new TQ | C |
| t3 | node B join | 200 | stable | ↑ | B |

**event 範例：**
- node B leave
- node B join
- route switch (B → C)
- route recovery (C → B)

---

## 🚀 進階評估

### 最適 OGM Interval 分析

| 指標 | 說明 |
|------|------|
| 收斂速度 | 越快越好 |
| 封包穩定性 | loss 越低越好 |
| Throughput | 越高越好 |
| 控制開銷 | OGM 數量 |

---

### 預期趨勢

| OGM Interval | 特性 |
|-------------|------|
| 200 ms | 收斂快，但控制封包多 |
| 500 ms | 平衡 |
| 700 ms | 偏省資源 |
| 1000 ms | 收斂慢但 overhead 低 |

---

## 🧠 延伸測試建議

### 1️⃣ 初始 Join 時間
- Batman 啟動 → 發現 neighbor 所需時間
- 指標：First neighbor discovery time

### 2️⃣ 多節點同時 Join / Leave
- 模擬多節點同時離線/上線
- 觀察 routing 是否震盪

### 3️⃣ 移動性影響（Mobility）
- 節點移動造成 TQ 波動
- 路由切換頻率變化

---

## ✅ 總結

本測試透過單一路徑與多路徑拓樸，評估 Mesh 網路在節點動態加入與離開時之路由收斂能力與資料恢復效能，並分析 OGM interval 對系統穩定性與反應速度之影響。

