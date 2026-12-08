# 今夜星 · Night Window

一个把「今晚适不适合看星星」压缩成一个数字的 HarmonyOS 观星气象与暗夜指数应用。

![首屏](docs/screenshots/portrait-1-poster.jpg)

## 这是什么

打开就是一张星空海报和一个 `0–100` 的综合观星指数：先给结论与最佳观测窗口，详细拆解、未来七天趋势、观星地图与权限隐私收口在手势纵滑与底部入口里。

```text
综合分 = 天气分 × 天空分 ÷ 100
```

| 分项 | 权重与口径 |
| --- | --- |
| **天气分** | 云量（含本地 + 区域实况云量偏差校准）、通透度（能见度 / 气溶胶 AQI 修正）、视宁度、露点差与风速，遇降水直接压零 |
| **天空分** | NASA VIIRS 全球离线光污染栅格（Bortle 1–9）× 月光压制（月相、月高与与目标角距） |
| **银河指数** | 银河核心高度角、月光、光污染、通透度、云量与降水综合评估 |

白天看不到星星，深空观测同时结合**天文夜**（太阳高度 `< −18°`）计算每晚连续可用窗口。

---

## 核心能力

| 能力 | 状态 | 说明 |
| --- | --- | --- |
| 天文内核（`core/astro`） | ✅ 已完成 | 儒略日、太阳/月球星历、天文暮光、银河核心高度角，纯函数零系统依赖 |
| 真实气象与 AQI 接入 | ✅ 已完成 | 接入自有气象代理服务（`server/`），支持 24h 逐小时、未来 7 天夜间预报与 AQI，含 HMAC 请求鉴权、ECDSA P-256 响应验签、配额保护与降级缓存 |
| 全球离线光污染栅格 | ✅ 已完成 | 内置 NASA VIIRS 压缩离线栅格（`ViirsBortle.ets`），毫秒级解码，不依赖联网即可查询任意经纬度 Bortle 等级 |
| 实况云量校准与群体短临 | ✅ 已完成 | 夜间 `18:00–06:59` 按 2 小时时段分桶记录实况，本地自动学习云量偏差；匿名聚合支持 K-匿名群体短临（`n ≥ 3`）与区域季节偏差基线（`GET /v1/bias`） |
| 观星地图与暗夜导航 | ✅ 已完成 | 花瓣地图夜间样式 + WGS-84 ⇄ GCJ-02 纠偏 + 实时观星指数热力网格 + 地点搜索 + 暗夜点收藏与外部导航唤起 |
| 桌面万能卡片 & 窗口提醒 | ✅ 已完成 | `2×2` / `2×4` 桌面服务卡片实时同步，支持写入系统日历观星窗口提醒 |
| 8 语种国际化 | ✅ 已完成 | 简中、繁中、English、日本語、한국어、Deutsch、Français、Español，跟随系统或手动切换 |
| 隐私门禁与低功耗合规 | ✅ 已完成 | 接入华为官方隐私管理服务（`@kit.AppGalleryKit`），未同意前零联网/定位/传感器调用；重力视差严格随 `UIAbility` 前后台同步释放，零后台硬件占用 |
| 多端自适应布局 | ✅ 已完成 | 适配手机竖屏、平板横竖屏、分屏与自由窗口 |

---

## 目录结构

```text
entry/src/main/ets/
├── core/
│   ├── astro/          天文历算（Astro.ets）与主题背景匹配（AstroTheme.ets）
│   ├── geo/            WGS-84 ⇄ GCJ-02 坐标转换与球面测距
│   ├── score/          综合/天气/天空/银河评分模型与窗口搜索
│   ├── weather/        API 鉴权/验签、气象源与本地缓存仓库
│   ├── map/            NASA VIIRS 离线光污染栅格、指数热力图、地点搜索与导航
│   └── data/           数据模型与暗夜站点表
├── viewmodel/          TonightViewModel（状态管理 V2：@ObservedV2 / @Trace）
├── pages/Index.ets     首屏海报、一镜到底未来七天、花瓣地图、底部 i 详情与权限中心
├── view/               仪表盘、逐小时云量曲线、月相、动效数字、隐私中心
├── common/             I18n、实况反馈存储/防抖上报、区域偏差缓存、收藏、卡片、日历提醒
├── widget/             2×2 与 2×4 桌面万能卡片
└── entryability/       EntryAbility（前后台生命周期同步）与 EntryFormAbility

server/                 Node.js 气象代理与实况反馈聚合服务（AGPL-3.0，含 34 项单测）
docs/                   架构设计、反馈治理方案、隐私政策、开发工具链文档
scripts/                私有镜像同步等辅助脚本
```

`core/astro` 与 `core/score` 不依赖 `@ohos.*` / `@kit.*`，可脱离 HarmonyOS 独立测试或移植。

---

## 构建与测试

### 客户端（HarmonyOS）

需要 DevEco Studio（目标 API 26，兼容 API 23 / HarmonyOS 6.1.0+）。

```bash
export DEVECO_SDK_HOME="/Applications/DevEco-Studio.app/Contents/sdk"
export PATH="/Applications/DevEco-Studio.app/Contents/tools/node/bin:/Applications/DevEco-Studio.app/Contents/tools/hvigor/bin:$PATH"

# 调试构建 HAP（先在 DevEco 自动生成本地调试签名）
hvigorw assembleHap --mode module -p product=default -p buildMode=debug --no-daemon

# 正式构建签名 APP（需本机配置 release 签名，严禁提交到仓库）
hvigorw assembleApp --mode project -p product=default -p buildMode=release --no-daemon
```

> **安全说明**：仓库内 `build-profile.json5` 的 `signingConfigs` 保持空数组，不包含任何 `.p12` / `.p7b` / `.cer`、签名密码或 API 密钥。

### 服务端（`server/`）

需要 Node.js 20+：

```bash
# 运行全部 34 项单元与 HTTP 契约测试
node --test server/*.test.js
```

服务端部署、环境变量与定时任务说明见 [server/README.md](server/README.md)。

---

## 相关文档

- 架构与设计：[docs/DESIGN.md](docs/DESIGN.md)
- 实况反馈数据治理与演进路线：[docs/FEEDBACK-GOVERNANCE-AND-ROADMAP.md](docs/FEEDBACK-GOVERNANCE-AND-ROADMAP.md)
- 隐私政策：[docs/PRIVACY-POLICY.md](docs/PRIVACY-POLICY.md)
- 开发与运维 MCP / Skill 工具链：[docs/DEV-TOOLING-MCP-SKILLS.md](docs/DEV-TOOLING-MCP-SKILLS.md)

---

## 素材授权

背景图来自 **ESA/Hubble & NASA**（CC BY 4.0），详见 [CREDITS.md](CREDITS.md)。

---

## 许可证

本项目分两部分授权，**允许商用**，但**修改后分发或对外提供服务必须开源**：

| 范围 | 许可证 | 含义 |
| --- | --- | --- |
| 客户端（`entry/`、`AppScope/` 等） | [GPL-3.0](LICENSE) | 分发修改版必须以相同协议公开完整源码 |
| 服务端（`server/`） | [AGPL-3.0](server/LICENSE) | 对外提供网络服务时，修改后也必须公开源码 |

素材授权独立于代码授权（ESA/Hubble & NASA，CC BY 4.0），署名要求见 [CREDITS.md](CREDITS.md)。
