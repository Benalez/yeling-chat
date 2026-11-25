# 05 · 穿戴设备健康数据接入指南（Android 小米手环 & iOS Apple Watch）

通过把小米手环或 Apple Watch 的步数、睡眠、心率、血氧、压力、锻炼时长同步到网关，网关会实时通过 Bridge 镜像到电脑端 AstrBot 的 `health.json`，让你的 AI 伙伴能真正关心你的作息和身体状态（例如发现你昨晚只睡了 5 小时主动提醒早睡、步数达标夸奖你等）。

---

## 一、第一步：在 AstrBot 端配置 `health.json` 落盘路径

在运行 AstrBot 的电脑上，打开 `bridge_config.json`（路线 A）或 `gateway_config.json`（路线 B）：

- **路线 A（`bridge_config.json`）**：
  ```json
  "health": {
    "output_file": "填写你 AstrBot 健康插件读取的 health.json 完整路径"
  }
  ```
- **路线 B（`gateway_config.json`）**：
  ```json
  "health_mirror_file": "填写你 AstrBot 健康插件读取的 health.json 完整路径"
  ```

保存后重启 Bridge / 网关。之后只要云端收到新的健康数据，就会以原子写入方式毫秒级同步到该 `health.json`。

### 标准化后的 `health.json` 字段说明（所有设备统一输出）

| 字段名 | 类型 | 说明 |
| :--- | :--- | :--- |
| `recorded_at` | string | 同步时间戳（自动转换 UTC 到北京时间 `+08:00`） |
| `date` | string | 本地日期 `YYYY-MM-DD`（同日增量自动合并，不会覆盖已有的睡眠等字段） |
| `source` | string | 数据来源（如 `mi_band` / `mi_fitness_csv` / `apple_watch_export`） |
| `steps` | int | 今日步数 |
| `sleep_hours` | float | 昨晚总睡眠时长（小时，自动剔除 `awake` 清醒段） |
| `sleep_deep_hours` | float | 深睡时长（小时，可选） |
| `sleep_core_hours` | float | 核心/浅睡时长（小时，可选） |
| `sleep_rem_hours` | float | 快速眼动 REM 时长（小时，可选） |
| `resting_bpm` | float | 静息心率（bpm） |
| `heart_bpm` | float | 日均心率（bpm） |
| `latest_bpm` | float | 最新瞬时/最近心率（bpm） |
| `heart_rate_max` / `min` | float | 今日最高/最低心率（bpm） |
| `blood_oxygen` | float | 血氧饱和度 SpO2（%，自动把 `0.98` 转为 `98`） |
| `stress` | int | 压力值（1~100，小米手环特色指标） |
| `active_energy_kcal` | float | 活动消耗能量（kcal） |
| `exercise_minutes` | int | 每日锻炼分钟数 |
| `distance_m` | int | 步行距离（米） |

---

## 二、Android 端：小米手环（7/8/9/10）接入教程

在 **AstrChat Android (`v0.5.0+5` 及以上)** 中，进入 **「设置 → 小米手环 / Apple Watch 接入与导入中心」**，已内置 3 种接入方式，按需任选：

### 方式 1：一键导入小米运动健康 / Zepp Life 导出文件（最简单、零配置）
1. 在手机打开 **「小米运动健康 (Mi Fitness)」** → 我的 → 设置 → 隐私与数据管理 → 导出个人健康数据（或 Zepp Life 导出数据），获得 `.csv` 或 `.zip` 文件。
2. 打开 AstrChat → 设置 → **「小米手环 / Apple Watch 接入与导入中心」** → 点击 **「选择小米手环 CSV / JSON / ZIP 文件导入」**。
3. App 会自动识别 `*_hlth_center_aggregated_fitness_data.csv`、`ACTIVITY.csv`、`SLEEP.csv`、`HEARTRATE_AUTO.csv`、`*.json` 或整个 `.zip` 压缩包，自动提取最新一天步数、深浅/REM 睡眠、心率、血氧、压力并上传到云网关！

### 方式 2：全自动后台实时 Webhook 推送（推荐长期使用）
在 AstrChat「穿戴设备健康同步」页面一键复制你的专属 **Webhook 地址**（形如 `https://chat.your-domain.com/api/v1/health/webhook?token=你的TOKEN`），配合以下任意工具实现全自动同步：

- **方案 2A：Notify for Xiaomi（直连小米手环，最省心）**
  1. 在手机安装 **Notify for Xiaomi** 并连接你的小米手环。
  2. 进入应用内的 **设置 → 第三方同步 / Webhook / HTTP POST**。
  3. 填入你的 Webhook 地址，即可在每次手环同步步数/心率/睡眠时自动推送。
- **方案 2B：小米运动健康 + Android Health Connect + 同步工具**
  1. 打开 **小米运动健康 → 我的 → 第三方数据**，开启 **Health Connect（健康连接）** 同步（Android 14+ 系统自带，Android 9~13 可装 Health Connect App）。
  2. 使用支持 Health Connect Webhook 转发的工具（如 Tasker Health Connect 插件或 Health Connect Sync）定时 POST 到你的 Webhook 地址。
- **方案 2C：MacroDroid / Tasker 定时推送（无需 Google 服务，国产系统通用）**
  1. 在 MacroDroid 新建宏：触发器选 **「定时（每 1~2 小时）」** 或 **「打开 AstrChat 时」**。
  2. 动作选 **「HTTP 请求 → POST」**，URL 填你的 Webhook 地址，Content-Type 选 `application/json`，Body 填标准 JSON（可直接参考 `templates/xiaomi_band_webhook_payload.json`）：
     ```json
     {
       "source": "mi_band",
       "steps": 8600,
       "latest_bpm": 76,
       "resting_bpm": 62,
       "sleep_hours": 7.2,
       "blood_oxygen": 98,
       "stress": 36,
       "active_energy_kcal": 380,
       "exercise_minutes": 30
     }
     ```
  3. **免 JSON 极简模式**：网关也支持直接用 **URL 参数 POST**（请求体留空即可）：
     ```text
     POST https://chat.your-domain.com/api/v1/health/webhook?token=你的TOKEN&source=mi_band&steps=8600&latest_bpm=76&sleep_hours=7.2&stress=36
     ```

### 方式 3：App 内手机硬件计步器 + 快速补录
在「穿戴设备健康同步」页面底部，支持一键读取 Android 手机硬件计步传感器 (`Sensor.TYPE_STEP_COUNTER`) 并手动快速补录心率/睡眠/血氧/压力值，同日已有字段自动合并不会互相覆盖。

---

## 三、iOS 端：Apple Watch 全自动接入教程

### 1. 配置健康导出 App Webhook（支持 Health Export / Health Auto Export）
1. 在导出 App 的 **Settings → Destinations → Webhook** 中开启 Webhook：
   - **URL** 填：`https://chat.your-domain.com/api/v1/health/webhook`
   - **Headers** 添加一行（**注意左右别填反！**）：
     - 左边（Header 名称）：`Authorization`
     - 右边（Header 值）：`Bearer 你的ACCESS_TOKEN`（`Bearer` 后面有一个空格）
   - *(或省略 Header，直接把 URL 填成 `https://chat.your-domain.com/api/v1/health/webhook?token=你的ACCESS_TOKEN`)*
2. 点击 **Save Webhook** 保存。
3. **关键优化**：把 **History window** 调成 **`2~3 days`** 并点 `Apply history window`（避免 30 天大包在 iOS 后台超时被系统取消）。

### 2. 配置 iOS「快捷指令」静默全自动导出（最稳！）
因为 iPhone 锁屏时 HealthKit 数据库会被系统加密，强烈推荐配合 iOS 自带 **「快捷指令 → 自动化」**：
1. 打开 **快捷指令 → 自动化 → `+`**。
2. 建议创建两条自动化（均选 **「立即运行」** 并关闭 **「运行时通知」**）：
   - **自动化 A**：触发条件选 **「App → 打开 AstrChat 时」** → 动作添加 **`Export Health Data`**（此时手机 100% 解锁，绝不失败！）。
   - **自动化 B**：触发条件选 **「特定时间」**（例如每天 `08:30` 推睡眠、`13:00`、`21:30`）或 **「充电器 → 断开连接时」** → 动作添加 **`Export Health Data`**。
