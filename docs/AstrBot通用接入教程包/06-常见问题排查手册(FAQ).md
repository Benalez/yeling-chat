# 06 · 常见问题排查手册（FAQ）

---

### Q1：健康 Webhook 报错 `HTTP 401: {"detail":"Unauthorized"}`
- **最常见原因**：在导出 App 的 **Headers** 中把 Key/Value 填反了（例如左边填了 `Bearer`，右边填了 Token）。
- **正确写法**：
  - Header 名称（左边）：`Authorization`
  - Header 值（右边）：`Bearer 你的ACCESS_TOKEN`（注意 `Bearer` 后面有一个空格）
- **懒人替代写法**：干脆删掉 Header，直接把 URL 写成：
  ```text
  https://chat.your-domain.com/api/v1/health/webhook?token=你的ACCESS_TOKEN
  ```
- 如果连续输错 10 次触发防爆破限流（HTTP 429），等待 2 分钟后重试即可。

---

### Q2：明明看到「正在输入中…」，却看不到 AI 发出来的回复？
- **原因**：常见于把**旧服务器配对配置直接改成了新部署网关地址**，手机本地 SQLite 缓存里旧记录序号（如 `105`）比新网关初始序号（如 `1`）高，导致新消息被去重跳过。
- **解决办法**：
  - 升级到 **AstrChat `v0.5.0+5` 及以上**（已内置 `seq_id` 服务器重置自动检测与恢复）；
  - 或在「设置 → 已保存的服务器」里删掉旧配置后，作为全新配置重新导入 `astrchat://pair?...` 配对串。

---

### Q3：iOS 退出 App 或锁屏后收不到主动消息？退出 App 会导致 AI 和网关断联吗？
- **不会断联**：你的电脑端 `AstrBot + Bridge` 是 7×24 小时直连 Cloudflare 云端网关的，退出手机 App 只是手机屏幕临时休眠，AI 和网关完全在线、消息都会存入云端数据库。
- **短时切后台（约 25~30 秒内）**：AstrChat 已接入 iOS 原生 `beginBackgroundTask` 保活窗口，短时切出或下拉通知栏不断联，且可弹出系统通知。
- **长期锁屏 / 划掉 App**：iOS 系统会在退出 30 秒后冻结普通无 APNs 进程，请按 [04-全端App安装与配对指南](./04-全端App安装与配对指南(Android-iOS-Windows).md) 免费配置 **Bark**（1 分钟接入苹果官方 APNs 通道，零耗电秒弹锁屏，点横幅直达聊天页）。

---

### Q4：Android 锁屏/后台收不到通知？
1. 在系统设置中给 AstrChat 开启 **通知权限** 与 **后台运行 / 电池无限制**；
2. 推荐在 AstrChat 设置页再绑定 **ntfy** 或 **通用 Webhook**（如 Server 酱 / Gotify），即使 App 被国产系统彻底杀掉后台也能收到离线唤醒通知。

---

### Q5：Apple Watch 后台自动导出日志提示 `Export was cancelled by the system`？
- **原因**：`History window` 默认 `30 days` 数据太大，超过 iOS 给后台任务的几秒执行时间上限。
- **解决**：把 `History window` 改为 **`2` 或 `3 days`** → 点 `Apply history window`，并在 iOS「快捷指令 → 自动化」中加一条「打开 AstrChat 时自动运行 `Export Health Data`」。

---

### Q6：小米手环在国内小米/华为/OPPO/vivo 手机上没有 Google Health Connect 怎么办？
- 完全不需要 Google 服务！AstrChat Android (`v0.5.0+5`+) 提供 3 种无 GMS 方案：
  1. **零配置导入**：在小米运动健康导出数据，打开 AstrChat → 设置 →「小米手环 / Apple Watch 接入与导入中心」直接导入 `.csv` / `.zip`；
  2. **自动实时推送**：使用 **Notify for Xiaomi** 或 **MacroDroid / Tasker** 定时 POST 到你的个人健康 Webhook（支持 JSON 或免 JSON URL 参数）；
  3. **手机计步器快填**：App 内可直接读取 Android 硬件计步传感器并快速上报。

---

### Q7：AstrBot 桥接提示连不上本地 `ws://127.0.0.1:6199/ws`？
1. 检查 AstrBot 后台的 `aiocqhttp` 平台是否已开启并保存；
2. 核对端口是否同为 `6199`；
3. 核对 `aiocqhttp` 里设置的 `ws_reverse_token` 与 `bridge_config.json` 的 `onebot.ws_token` 是否完全一致；
4. 访问 `https://chat.your-domain.com/api/v1/health` 确认 `bridge_connected` 与 `onebot_connected` 均为 `true`。

---

### Q8：能不能把 AstrBot 整个项目直接迁到 Cloudflare？
- **不建议**。Cloudflare Workers 免费层不能运行完整 Python AstrBot 生态；Cloudflare Containers 虽支持 Docker，但需付费计划且本地磁盘默认是易失性的（休眠/重启清空文件），不适合需要 24 小时常驻和持久化记忆的 AstrBot。
- **推荐方案**：
  - 零成本：保持 **家机跑 AstrBot + 免费 Cloudflare 云网关**；
  - 想要 24 小时云端托管：买一台常规 Linux 轻量应用服务器（2 核 2G/4G，常见活动 30~100 元/年），自带持久化硬盘跑 Docker 版 AstrBot + `AstrChat-Bridge`，照样对接你的 Cloudflare 域名。
