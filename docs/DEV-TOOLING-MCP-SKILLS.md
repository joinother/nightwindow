# 开发与运维工具链：MCP、Skill 与 CLI 清单

> 仅用于开发机上的文档检索、构建签名、真机联调、AGC 发布与服务端运维，**不随 HAP/APP 打包，也不改变应用运行时的离线/隐私边界**。
> 严禁将任何 API Key、Token、AK/SK、签名密码或证书文件（`.p12` / `.p7b` / `.cer` / `*.token`）写入仓库或配置文件。

---

## 1. MCP Servers（Model Context Protocol）

| MCP 名称 | 来源 / 接入方式 | 端点或启动方式 | 在本项目中的用途 |
| --- | --- | --- | --- |
| `harmonyos_developer_knowledge` | `harmonyos` 插件内置 | `https://connect-api.cloud.huawei.com/api/developerknowledge/mcp` | 写 ArkTS/ArkUI 代码前核对华为官方文档、API 起始版本、权限/ACL 约束、功耗与生命周期规范（`searchDocuments` → `getDocumentsById`） |
| `gemini-api-docs` | `gemini-api` 插件内置 | `https://gemini-api-docs-mcp.dev` | 检索 Gemini API / SDK 最新文档与迁移规范 |
| `chrome-devtools` | 本地 CLI / `chrome-devtools-plugin` 插件 | `npx -y chrome-devtools-mcp@latest` | 网页调试、隐私政策/站点页面验收、性能（LCP）、无障碍与网络请求排查 |

> 注：如果开发机还装有创作类 MCP（如 `tripo-studio` 3D 生成、`suno` 音频生成），它们按需服务于资产制作，不参与本应用构建与运行时。

### 脱敏配置参考（`~/.gemini/config/mcp_config.json`）

```json
{
  "mcpServers": {
    "chrome-devtools": {
      "command": "npx",
      "args": ["-y", "chrome-devtools-mcp@latest"]
    }
  }
}
```

插件自带的 `harmonyos_developer_knowledge` 与 `gemini-api-docs` 由对应插件的 `mcp_config.json` 自动注册，无需重复手写。

---

## 2. 已安装插件与核心 Skills

### 2.1 插件内置 Skills（`~/.gemini/config/plugins/`）

| 插件 | Skill 名称 | 用途 |
| --- | --- | --- |
| `harmonyos` | `harmonyos-knowledge-mcp` | 强制“先查官方全文再写鸿蒙代码”的检索工作流（Stage 模型、ArkUI、传感器、Ability、Window、权限等） |
| `harmonyos` | `hmos-connect-api-cli-skill` | 内嵌 `connect-api-cli` 脚本操作华为 AGC：登录、查 App ID、构建 `assembleHap`/`assembleApp`、真机 `hdc` 安装、上传 `.app`、邀请测试与发布审核 |
| `harmonyos` | `agc-profile-acl` | 查询/核对华为 AGC 证书、签名 Profile（`.p7b`）与受限权限（ACL）生效状态 |
| `chrome-devtools-plugin` | `chrome-devtools` / `debug-optimize-lcp` / `a11y-debugging` / `cookie-debugging` / `memory-leak-debugging` / `troubleshooting` | Web 站点与隐私政策页联调、核心性能指标与排障 |
| `gemini-api` | `gemini-api-dev` / `gemini-api-cli` / `gemini-live-api-dev` / `gemini-omni-flash-api` / `genie-4-live-world` | Gemini API/CLI 开发参考 |

### 2.2 本机自定义 Skills（`~/.gemini/config/skills/`）

| Skill 名称 | 用途 | 本地凭据位置（不入库，权限 `0600`） |
| --- | --- | --- |
| `workbench-aliyun-ecs` | 通过阿里云 Workbench CLI（`exec` / `upload` / `download`）运维 ECS 服务器（部署 `nightwindow-api`、`systemd` 定时器、查看日志、核对静态站点与备份脚本） | `~/.workbench/config.json` |
| `harmony-dashboard-api` | 通过开源鸿蒙应用市场第三方看板 API 按需实时查询下载量、评分、增长榜与市场总量（无密钥、仅带 `User-Agent`，遵循不原样落盘/不宣称官方数据条款） | 无需凭据 |
| `clash-verge-control` | 诊断本机代理网络、测速切换节点，解决 GitHub/NASA/上游数据抓取超时问题 | 本机 Clash Verge 配置文件 |

---

## 3. 本机配套 CLI 与自动化脚本

| 工具 / 脚本 | 用途 | 备注 |
| --- | --- | --- |
| DevEco `hvigorw` | 命令行编译 Debug HAP 与签名 Release `.app` | 需设置 `DEVECO_SDK_HOME`；`build-profile.json5` 仓库版保持 `"signingConfigs": []` |
| OpenHarmony `hdc` | 真机安装 HAP、抓取 `hilog`、通过 `hidumper -s 3601 -a -o` 验证前后台传感器零残留 | 无线/USB 调试设备 |
| `node --test server/*.test.js` | 运行 `nightwindow-api` 全量 34 项服务端单元与契约测试 | 覆盖鉴权、限流配额、反馈合并、区域偏差与评估报告 |
| `scripts/gitee-mirror-auto.sh` | Mac `launchd` 定时把完整 Git 历史镜像到私有 Gitee 备份仓 | 凭据读取自 `~/.config/skyinstrument/gitee.token`（`0600`，不入库） |

---

## 4. 新机器恢复顺序（5 分钟清单）

1. 安装 DevEco Studio（含 API 26 SDK 与 `hdc` / `hvigorw`）及 Node.js 20+；
2. 安装插件 `harmonyos`、`chrome-devtools-plugin`（按需装 `gemini-api`），配置本机自定义 Skill（`workbench-aliyun-ecs` 等）；
3. 单独恢复本地凭据文件（全部 `chmod 600`，严禁入库）：
   - `~/.agc/agc_private.json`（AGC 账号与发布配置）
   - `~/.workbench/config.json`（阿里云 Workbench 最小权限 RAM 子账号）
   - `~/.config/skyinstrument/gitee.token`（Gitee 私有备份令牌）
   - 本地 `build-profile.json5` 签名配置与 `ApiAuthSecret.local.ets`；
4. 运行 `node --test server/*.test.js` 与 `hvigorw assembleHap` 验证工具链就绪。
