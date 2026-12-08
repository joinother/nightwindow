# 今夜星（Night Window）实况反馈数据治理与演进设计

> 状态：阶段 0 / 阶段 1 / 阶段 2 / 阶段 3 离线体检均已落地并通过单测与 Release 编译
> 关联代码：
> - 客户端：[FeedbackStore.ets](../entry/src/main/ets/common/FeedbackStore.ets)、[FeedbackUploader.ets](../entry/src/main/ets/common/FeedbackUploader.ets)、[RegionalBiasStore.ets](../entry/src/main/ets/common/RegionalBiasStore.ets)
> - 服务端：[server/feedback.js](../server/feedback.js)、[server/build-regional-bias.js](../server/build-regional-bias.js)、[server/feedback-report.js](../server/feedback-report.js)、[server/server.js](../server/server.js)
> - 隐私声明：[docs/PRIVACY-POLICY.md](./PRIVACY-POLICY.md)

---

## 1. 背景与现状诊断

### 1.1 当前链路
今夜星已在 v1.0 跑通「本地 2 小时夜间分桶校准 + 匿名反馈上报」闭环：
- 客户端在 `18:00–06:59` 开放 4 档实况反馈（`0` 无云透亮 5% / `1` 少量薄云 25% / `2` 多云遮挡 55% / `3` 阴天无星 90%），本地按 `YYYY-MM-DD#HH` 分桶去重存储，满 30 天内 3 个独立夜晚后自动校准本地云量预报误差；
- 若用户开启「匿名统计」（默认开，可在隐私中心随时关闭），客户端通过 `POST /v1/feedback` 上报 `0.1°` 粗网格匿名样本；
- 服务端将校验后的记录追加写入 `/var/lib/nightwindow/feedback.jsonl`，每日 `03:20` 纳入本地打包、`08:30` 自动同步至 Gitee 私有仓 `skyinstrument-ops-records/metrics/nw-feedback.jsonl`。

### 1.2 真实数据暴露出的问题
复盘 2026-12-07 首批落盘的 127 条样本发现：
1. **中间态脏记录污染**：同一网格同一天（如 `22.9,113.9` 46 条、`30.7,104.1` 41 条）中 `0/1/2/3` 分布几乎均等。原因是用户在按钮间反复切换确认时，每次点击都触发了 `FeedbackUploader.flush()`，服务端 `fs.appendFileSync` 无条件追加，导致单次体验写出数十条互相矛盾的记录。
2. **缺少独立来源计数**：当前服务端纯追加，无法区分「10 位不同星友反馈晴空」与「1 位用户点选 10 次」，因此不能直接用于众包实况或区域模型偏置计算。
3. **特征维度偏薄**：当前只记录 `predicted`（总云量）与 `actual`（实况档位），后期归因时难以区分是低云、高湿薄雾还是高层卷云造成的误差。

---

## 2. 隐私与产品边界（不可突破红线）

所有后续演进必须严格满足 [PRIVACY-POLICY.md](./PRIVACY-POLICY.md) 的既有承诺，不得引入任何新增权限或个人身份标识：

1. **零账号、零设备 ID、零落盘 IP**：服务端严禁把客户端 IP、UA 或任何可持久追踪 ID 写入磁盘或日志。
2. **粗网格与粗时段**：落盘最小空间粒度为 `0.1°`（约 11 km），对外聚合展示最小空间粒度为 `0.5°`（约 55 km），时间粒度为 2 小时夜间桶。
3. **严格 K-匿名（`K ≥ 3`）**：任何向其他用户展示的周边实况或区域偏置，必须满足**至少 3 个独立匿名来源**才对外输出，避免反推单人位置与作息。
4. **绝不做 UGC 社交/自由文本**：坚持「一点即走」的极简结构化档位，不引入评论区、昵称或图片上传，彻底规避内容合规风险。

---

## 3. 阶段 0（v1.1 优先）：防污染护栏与同槽去重覆盖

> 目标：在正式上线初期就把进入 `feedback.jsonl` 的每一条真实数据洗干净，为后续所有数据能力打牢地基。

### 3.1 客户端防抖上报（`FeedbackUploader.ets`）
- **4 秒合并防抖**：用户点击实况档位后，本地 `FeedbackStore` 立即生效以保证 UI 零延迟响应，但网络上报改为 `FeedbackUploader.scheduleFlush(ctx, lat, lon, version, 4000)`；4 秒内再次改选则重置计时器，只上报最终确认值。
- **退场兜底**：详情抽屉关闭或 `Ability` 切后台（`onBackground`）时，若存在挂起的防抖计时器则立即取消并执行一次 `flush()`，避免用户点完马上划走导致漏报。
- **重复值拦截**：若用户再次点击当前已上传成功的同一档位，不重置 `uploaded` 标志，不重复上报。
- **v1.1 可选扩展字段**（全部无隐私属性，老版本不传时服务端保持兼容）：
  - `humidity`：当小时相对湿度（`0–100` 整数）
  - `dew_spread`：气温与露点差（整数 °C，反映结霜/薄雾风险）
  - `bortle`：当地光污染等级（`1–9` 整数）

### 3.2 服务端内存同槽去重与合并窗口（`server/server.js`）

#### A. 匿名日轮换来源键（绝不落盘）
服务端在内存中维护一个每日凌晨（北京时间 00:00）自动轮换的 32 字节随机盐 `dailySalt`（进程重启即重新生成，永不写盘）：
```js
sourceHash = HMAC-SHA256(dailySalt, clientIp).slice(0, 16) // 仅驻留内存
slotKey    = `${sourceHash}|${city_grid}|${date}|${hour}`
```
- **隐私证明**：跨日不可关联、重启即焚、绝不写入 `feedback.jsonl` 或日志，完全不构成个人身份标识；
- **业务作用**：可准确识别「同一匿名来源在同一晚同一 2 小时时段内的改选」与「独立来源数 `uniqueSources`」。

#### B. 同槽覆盖与 3 分钟延迟落盘（消除中间态垃圾）
服务端新增内存暂存表 `pendingSlots: Map<slotKey, { rec, timer, firstSeen }>` 与当日已提交槽位集合 `committedSlots: Map<slotKey, actual>`：
1. 收到 `POST /v1/feedback` 的一条有效记录后：
   - 计算 `slotKey`；
   - **单源频控**：同一 `sourceHash` 当日最多接受 12 个不同 `slotKey`（覆盖整晚 6 个时段 × 2 个观测点），超限静默丢弃（防脚本灌水）；
   - **若该 `slotKey` 仍在 3 分钟合并窗口内**：直接用新 `actual` 覆盖内存中的 `rec` 并重置落盘计时器，**不追加写盘**；
   - **3 分钟无新改动（或收到 `SIGTERM` 优雅退出时）**：一次性将最终 `rec` 写入 `feedback.jsonl`；
   - **若超过 3 分钟后同一 `slotKey` 再次改选**：仅当新 `actual !== committedSlots.get(slotKey)` 时，允许最多追加 1 次纠错记录并标记 `"rev": 2`（拒绝无限反复刷屏）。
2. 同时维护一个轻量的**实时周边统计内存桶**（见阶段 1），同槽改选时原地更新统计计数而不重复计数。

### 3.3 落盘格式（100% 向后兼容）
```json
{
  "received": "2026-12-08",
  "city_grid": "30.7,104.1",
  "date": "2026-12-08",
  "hour": 22,
  "predicted": 68,
  "actual": 1,
  "ver": "1.1.0",
  "humidity": 78,
  "dew_spread": 3,
  "bortle": 6
}
```
> 注：2026-12-07 的 127 条开发测试样本在后续离线分析时按 `received <= "2026-12-07"`（或 `ver == "1.0.0"` 首批内测日）统一排除，不混入生产建模。

---

## 4. 阶段 1（v1.1.5）：周边今夜实况速报（Crowd Nowcast）

> 痛点：气象模型在盆地、山地、沿海经常“报晴实阴”或“报阴实晴”。出发前看到附近星友刚抬头确认过的实况，是最强的实用价值。

### 4.1 服务端聚合逻辑（零额外请求、零额外和风消耗）
- 服务端在内存中按 `0.5°` 粗网格（与现有天气缓存 `wx-cache` 同网格）保留**近 120 分钟内**的有效 `slotKey` 记录；
- 当 `GET /v1/wx` 或 `GET /v1/week` 命中该 `0.5°` 网格时，顺手计算周边实况摘要并附加可选字段 `crowd`：
  - **独立来源数**：`n = 去重后的 sourceHash 数量`；
  - **K-匿名门槛**：`n < 3` 时**不返回 `crowd` 字段**；
  - **稳健聚合**：取 `actual` 的中位数（四舍五入为 0–3 档），同时计算一致率 `consensus`（落入中位数 ±1 档内的比例）；若 `consensus < 0.6`（说明局部地形差异太大、意见分裂）也不展示；
  - 返回结构示例：
    ```json
    "crowd": {
      "n": 5,
      "level": 0,
      "obsCloud": 5,
      "updatedAt": 1796745600000
    }
    ```
- 下行自动包含在现有 ECDSA P-256 响应签名保护内。

### 4.2 客户端呈现规范
- 仅在满足 `crowd.n >= 3` 且与当前预报云量偏差 `|obsCloud - predicted| >= 20`（或明确反转：预报多云/阴但实况晴、或预报晴但实况阴）时展示；
- 放置于详情抽屉「逐时云量」卡片顶部，单行极简胶囊，不弹通知、不抢主视觉：
  > `实况速报 · 周边 5 位星友近 2 小时反馈「无云透亮」（优于预报）`
- 同步补齐 8 语种文案（[I18n.ets](../entry/src/main/ets/common/I18n.ets)）。

---

## 5. 阶段 2（v1.2）：区域气象模型偏置图谱（冷启动校准）

> 痛点：新用户装完今夜星的前几周还未攒满 3 个本地观测夜，无法享受个人校准。

### 5.1 离线建模任务（ECS 每日凌晨运行）
新增轻量离线脚本（可挂入 ECS 定时任务，每日 04:00 运行，耗时 < 2 秒）：
- 读取 `feedback.jsonl`，过滤掉内测噪声日与非法记录；
- 按 **`0.5°` 网格 × 季节（或近 90 天滑动窗口）** 分组计算 `error = OBS_CLOUD[actual] - predicted`；
- **启用门槛**（严格防过拟合）：
  - 独立观测夜晚数 `distinctNights >= 15`；
  - 有效样本条数 `samples >= 30`；
- **稳健估计**：采用 10% 截尾均值（Trimmed Mean）抑制极端误点，偏置值安全钳制在 `[-15, +15]`（比个人本地校准 `[-20, +20]` 更保守）；
- 输出静态文件 `/var/lib/nightwindow/regional-bias.json`，通过 `GET /v1/bias`（带 ECDSA 签名、客户端 7 天本地缓存）下发。

### 5.2 客户端融合优先级（与本地校准平滑衔接）
设个人本地校准有效夜数为 `localNights`（来自 `FeedbackStore.stats`）：
- `localNights === 0`：采用 100% 区域偏置（若该网格存在有效条目）；
- `localNights === 1..2`：区域偏置按 `0.7 / 0.4` 权重衰减；
- `localNights >= 3`：完全切回用户个人本地校准（尊重用户常去观测点的微气候特性）。

---

## 6. 阶段 3（v1.3+）：算法复盘与暗夜选点反哺

1. **月度预报精度复盘报告**：
   - 利用 `feedback.jsonl` 中的 `predicted`、`actual`、`humidity`、`dew_spread`、`bortle`，按城市/地形/湿度区间计算 MAE 与乐观/悲观偏差；
   - 识别和风预报的系统性短板（例如高湿薄雾或川渝盆地低云漏报），科学调优观星指数与银河指数的露点/湿度惩罚曲线。
2. **暗夜选点地图实况与热门暗夜点验证**：
   - 长期统计 `bortle <= 4` 暗夜网格的夜间实况活跃度与晴空兑现率，筛选“天文爱好者用脚投票验证过”的高可靠性暗夜观星点，反哺附近暗夜地推荐排序。

---

## 7. v1.1 实施与验收清单（阶段 0）

### 代码改动范围
1. [FeedbackUploader.ets](../entry/src/main/ets/common/FeedbackUploader.ets)：新增 `scheduleFlush()` 4 秒防抖、`flushNow()` 退场兜底、上报负载可选附带 `humidity` / `dew_spread` / `bortle`。
2. [Index.ets](../entry/src/main/ets/pages/Index.ets) / 详情抽屉：点击实况档位改为调用 `scheduleFlush()`；抽屉关闭与 `onBackground` 调用 `flushNow()`。
3. [server/server.js](../server/server.js)：新增 `dailySalt` 内存日轮换、同槽 `slotKey` 3 分钟合并覆盖、单源日上限 12 槽、`SIGTERM` 优雅刷盘。
4. [server/server.test.js](../server/server.test.js)：新增单测覆盖「同槽反复改选只落盘 1 条最终值」「不同来源同槽独立计数」「超 12 槽频控」「重启/SIGTERM 不丢暂存数据」「落盘 JSON 绝对不含 IP/salt/sourceHash」。

### 验收标准
- 客户端连续快速切换 `0 → 1 → 2 → 3` 共 4 次，网络抓包仅发 **1 次** `POST /v1/feedback`，且 `feedback.jsonl` 只落盘 **1 条**最终值；
- 服务端 `feedback.jsonl` 经正则扫描确认 **0 IP、0 设备标识、0 密钥**；
- `node --test server/*.test.js` 全量通过，现行 v1.0 客户端（不带扩展字段）100% 向后兼容。
