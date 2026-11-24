# Cloudflare Workers 云网关 + 家里 AstrBot 桥接部署指南

本指南帮助你在 **5 分钟内** 把 AstrChat 网关部署到 **Cloudflare Workers 免费计划**（免信用卡、免公网 IP、自带正规 HTTPS），再由家里电脑运行轻量 `bridge/` 连入云端，让手机随时随地与家里的 AstrBot（含语音、表情包、主动消息、Apple Watch 健康提醒）实时通信。

---

## 一、部署 Cloudflare Worker 网关

### 1. 安装依赖并登录 Cloudflare

```bash
cd cloudflare-gateway
npm install
npx wrangler login
```

### 2. 一键部署 Worker

```bash
npm run deploy
```

> 默认使用 Durable Object 内置的 **SQLite 存储**（免费计划 5 GB，支持 WebSocket 休眠，空闲 0 计费，**不需要绑卡或开通 R2**）。  
> 如果后续想把大图/语音改存到 Cloudflare R2（10 GB/月免费），只需运行 `npx wrangler r2 bucket create astrchat-media`，取消 `wrangler.toml` 中 `[[r2_buckets]]` 的注释，再 `npm run deploy` 即可自动切换。

### 3. 设置访问密钥（必填）

```bash
npx wrangler secret put ACCESS_TOKEN
```
输入一段高强度随机字符串（例如 32 位以上字母数字），这是手机 App 连接云网关的凭证。  
可选设置独立的桥接密钥（不设则默认复用 `ACCESS_TOKEN`）：
```bash
npx wrangler secret put BRIDGE_TOKEN
```

### 4. 绑定自定义域名（国内网络必做）

Cloudflare 默认分配的 `*.workers.dev` 在国内普遍受阻，建议绑定一个自己的域名：

1. 进入 Cloudflare 控制台 → **Workers & Pages** → 点开 `astrchat-gateway`。
2. 切到 **Settings → Domains & Routes → Add → Custom Domain**。
3. 填入子域名（如 `chat.yourdomain.com`），Cloudflare 会自动签发正规 TLS 证书。
4. 浏览器访问 `https://chat.yourdomain.com/api/v1/health`，返回 `{"ok":true,...}` 即成功！

---

## 二、在家里电脑启动 AstrBot Bridge

家里电脑无需暴露任何公网端口，也无需配置内网穿透或自签证书。

1. 确认家里电脑上的 **AstrBot** 已启用 `aiocqhttp` 平台实例（默认监听 `ws://127.0.0.1:6199/ws`）。
2. 复制配置模板：
   ```powershell
   cd bridge
   copy bridge_config.example.json bridge_config.json
   ```
3. 编辑 `bridge/bridge_config.json`：
   - `cloud.base_url`：填入你的 Cloudflare 域名（如 `https://chat.yourdomain.com`）
   - `cloud.token`：填入刚才设置的 `BRIDGE_TOKEN`（或 `ACCESS_TOKEN`）
   - `onebot.ws_url` / `onebot.ws_token`：与 AstrBot `aiocqhttp` 保持一致
   - `health.output_file`（可选）：如果你使用了 Apple Watch 健康监测插件，填入本机 `health.json` 路径（如 `D:\Gemini\yeling_chat\gateway\gateway_data\health.json`），云端收到健康上报后会自动落盘同步。
4. 双击 `bridge/start_bridge.bat` 启动测试；长期后台守护可运行 `bridge/watchdog_bridge.ps1`。

看到终端打印：
- `Connected to local AstrBot`
- `Connected to Cloudflare Gateway`

即可开始聊天！

---

## 三、在 iPhone 上连接与个性化设置

1. 从 GitHub Actions 最新一次运行产物中下载 `AstrChat-iOS-unsigned.ipa`，通过 **SideStore / AltStore / TrollStore** 安装到 iPhone。
2. 打开 **AstrChat**：
   - 填写网关地址：`https://chat.yourdomain.com`
   - 填写 `Access Token`（**无需填写自签证书指纹**）
   - 点击 **测试连接 → 保存并进入聊天**
3. 进入 App 右上角 **设置**：
   - 直接修改 **AI 伙伴昵称、我的昵称、伙伴头像、我的头像**（自动同步云端与家里 Bridge）。
   - 在 **iOS 锁屏推送** 卡片中填入你的 **Bark URL**（`https://api.day.app/你的Key`）并选择提示音，点 **保存推送配置 → 测试推送**。
   - 在 **快捷指令面板** 中按你的 AstrBot 插件自由增删常用指令按钮（例如 `/语音 状态`、`/课表 今天`、`/reset`）。
   - 如需同步 Apple Watch 健康数据，点击 **复制健康 Webhook** 贴进 iOS 快捷指令或 Health Export 即可（正规 HTTPS，不再需要安装描述文件证书！）。
