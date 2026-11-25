# 01 · AstrBot 端配置指南（OneBot v11 适配器）

无论你选择 **路线 A（Cloudflare 云端网关）** 还是 **路线 B（本地 Python 网关）**，第一步都是在运行 **AstrBot** 的电脑上开启内置的 **OneBot v11 (`aiocqhttp`) 反向 WebSocket** 适配器。

---

## 一、在 AstrBot 管理面板启用 `aiocqhttp`

1. 打开你的 AstrBot Web 管理后台（默认 `http://127.0.0.1:6185`）。
2. 在左侧菜单进入 **「消息平台」→「新增平台」**，选择 **`aiocqhttp (OneBot v11)`**。
3. 填写以下推荐配置：
   - **ID / 名称**：自定义，例如 `astrchat_app`
   - **反向 WebSocket 主机 (ws_reverse_host)**：`127.0.0.1`（如果桥接/网关与 AstrBot 在同一台电脑，填 `127.0.0.1` 最安全）
   - **反向 WebSocket 端口 (ws_reverse_port)**：`6199`（如被占用可改成其他端口，保持两端一致即可）
   - **反向 WebSocket Token (ws_reverse_token)**：
     - 可留空（仅限本机 `127.0.0.1`），或填一个自定义强口令（例如 `my-onebot-secret-token`）。
     - **注意**：如果这里填了 Token，后面 `bridge_config.json`（路线 A）或 `gateway_config.json`（路线 B）里的 `onebot.ws_token` **必须一字不差填成相同值**！
   - **启用状态**：打开开关并点击 **保存**。

---

## 二、验证 OneBot v11 监听端口已就绪

保存后等待 3 秒，在 AstrBot 日志中看到类似下面字样即表示监听成功：

```text
[aiocqhttp] 启动反向 WebSocket 服务器: ws://127.0.0.1:6199/ws
```

也可以在运行 AstrBot 的电脑终端中检查端口：
- **Windows (PowerShell)**：
  ```powershell
  Test-NetConnection 127.0.0.1 -Port 6199
  ```
  看到 `TcpTestSucceeded : True` 即正常。
- **Linux / macOS**：
  ```bash
  ss -tlnp | grep 6199
  ```

---

## 三、关于表情包意图识别、语音与主动消息

AstrChat 网关/桥接层已原生兼容 AstrBot 的 OneBot v11 生态，无需魔改 AstrBot 核心代码：

1. **表情名称优先识别意图**：
   - 当真人在 App 中发送内置 QQ 表情或已命名的自定义 GIF/图片表情包时，桥接会自动把语义标签 `[表情:名称]`（如 `[表情:委屈哭哭]`、`[表情:抱抱]`）传给 AstrBot，让大模型直接准确理解你的情绪和意图。
2. **语音消息（如 GPT-SoVITS / Edge-TTS 插件）**：
   - AstrBot 插件发出的本地 WAV/MP3/M4A 音频路径，会由 `AstrChat-Bridge` 自动读取并上传（带 SHA-256 秒传去重）到云端，手机端点击气泡即可直接播放。
3. **主动消息 / 定时提醒插件**：
   - 只要 AstrBot 定时任务向用户 UIN（默认 `200000001`）调用 OneBot `send_private_msg`，消息会实时穿过桥接与网关，自动推送到你的手机（锁屏/退后台时自动触发 Bark / ntfy / Webhook）。
4. **穿戴设备健康联动插件**：
   - 任何读取本地 `health.json` 的 AstrBot 健康/作息插件，只需在桥接配置中填好 `health.output_file` 路径，即可实现小米手环 / Apple Watch 数据实时自动落盘。
