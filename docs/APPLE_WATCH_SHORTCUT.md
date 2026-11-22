# Apple Watch / iPhone 健康数据配置指南（纯网关直传 · 无需 iCloud）

本指南通过 `yeling-gateway` 直接从 iPhone 接收 Apple Watch 健康数据（不再依赖 iCloud 云盘同步），让**夜绫**在对话中感知你的睡眠、步数、心率与血氧状态，并在**睡眠偏少 / 步数过低 / 心率偏高 / 血氧偏低**时主动发消息关心你。

---

## 一、先让 iPhone 信任网关自签 HTTPS 证书（仅需一次）

因为网关走自签 HTTPS（`https://frp-cup.com:56670`），首次在 iPhone 安装信任一次证书后，无论是《Health Auto Export》还是系统《快捷指令》都能在后台静默加密上报：

1. 直接用 iPhone **Safari 浏览器**打开：`https://frp-cup.com:56670/cert`
2. 点击页面里的 **显示详细信息 → 访问此网站** → 弹出「此网站正尝试下载一个配置描述文件」时点 **允许**。
3. 打开 iPhone **设置 → 已下载描述文件** → 右上角 **安装**。
4. 打开 **设置 → 通用 → 关于本机 → 证书信任设置** → 开启 `YelingChatGateway` 的 **完全信任** 开关。

---

## 二、选择任意一种零 iCloud 直传方式

### 方式 A（推荐）：App Store 安装《Health Auto Export》全自动后台同步
免手写快捷指令，可全自动在后台定时推送 Apple Watch 数据：
1. 在 App Store 下载安装 **Health Auto Export**，开启「健康」读取权限。
2. 新建一个 **Automated Export（REST API / Webhook）**：
   - **URL**：`https://frp-cup.com:56670/api/v1/health/webhook`
   - **Headers**：`Authorization` = `Bearer <填写 gateway_config.json 中的 auth.access_token>`
   - **Export Format**：`JSON`（Export Version v2 默认 `data.metrics` 格式可直接识别）
   - **Metrics** 勾选：`Steps`、`Sleep Analysis`、`Resting Heart Rate`、`Heart Rate`、`Active Energy`、`Blood Oxygen Saturation`
   - **Sync Cadence**：每小时或每次打开/后台自动推送即可。

---

### 方式 B（零第三方 App）：苹果原生《快捷指令》HTTP POST 直传
1. 打开 **快捷指令 → +**：用 **查找健康样本** 分别读取：
   - 睡眠分析（昨夜睡眠时长）→ `sleep_hours`
   - 步数（今日累计）→ `steps`
   - 静息心率（最新 1 条）→ `resting_bpm`
   - 心率（最新 1 条）→ `latest_bpm`
   - *(可选)* 活动能量 `active_energy_kcal`、血氧 `blood_oxygen`
2. 添加 **获取 URL 内容**：
   - **URL**：`https://frp-cup.com:56670/api/v1/health/report`
   - **方法**：`POST`
   - **请求头**：`Authorization` = `Bearer <填写 gateway_config.json 中的 auth.access_token>`，`Content-Type` = `application/json`
   - **请求体 (JSON)**：传入上述字段（无需每次传全，网关会自动保留当天已传过的其他指标）
3. 在 **快捷指令 → 自动化** 添加 `08:30`、`13:00`、`19:00`、`22:30` 及「打开夜绫 App 时」自动静默执行（**立即运行** + 关闭**运行时通知**）。

---

## 三、电脑端已生效的配置
- **数据落盘**：只读取并保存在本地 `D:\Gemini\yeling_chat\gateway\gateway_data\health.json`，已完全关闭 iCloud 镜像。
- **对话感知（`astrbot_plugin_health_icloud`）**：自动读取本地 `health.json`，为 `200000001` 私聊注入身体状态参考。
- **异常主动关心（`astrbot_plugin_body_monitor`）**：目标已指向 `yeling_app:FriendMessage:200000001`，检测睡眠 `< 5.0h`、18 点后步数 `< 2000`、心率 `>= 95 bpm`（`180` 分钟冷却）、血氧 `< 94%`，避开 `01:00–07:59` 夜间静默，以夜绫口吻主动发消息关心并触发 Bark 推送。
