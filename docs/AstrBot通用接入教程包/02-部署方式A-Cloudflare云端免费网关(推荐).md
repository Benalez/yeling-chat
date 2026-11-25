# 02 · 部署方式 A：Cloudflare 云端免费网关（推荐）

本方案把聊天网关托管在 **Cloudflare Workers + Durable Object SQLite**（免费层完全够个人长期使用），家里电脑只需运行一个轻量 Python 桥接脚本向外主动连接 Cloudflare，**无需公网 IP、无需路由器端口映射、无需付费内网穿透**。

---

## 一、准备工作（约 5 分钟）

1. **一个 Cloudflare 账号**：前往 `https://dash.cloudflare.com` 免费注册。
2. **一个自定义域名**（强烈推荐！因为免费子域名 `*.workers.dev` 在国内网络常常无法直连）：
   - 可以在 **腾讯云 / 阿里云** 买一个便宜域名（如 `.top` / `.xyz` / `.site`，首年通常 **8~15 元人民币**），或者直接在 Cloudflare 注册。
   - **改 NS 托管到 Cloudflare**：
     1. 在 Cloudflare 后台点击 **「添加域 (Add a domain)」** → 输入你的域名 → 选择 **Free（免费计划）**。
     2. Cloudflare 会分配两个 NS 服务器地址（例如 `xxx.ns.cloudflare.com`、`yyy.ns.cloudflare.com`）。
     3. 回到腾讯云/阿里云域名管理页 → **修改 DNS 服务器** → 选「自定义/非本平台 DNS」→ 填入这两个 NS 地址并提交。
     4. 等待 5~15 分钟，Cloudflare 状态变为 **Active（有效）** 即可。

---

## 二、部署 Cloudflare Workers 云端网关

在任意一台装有 **Node.js 18+** 的电脑上进入仓库的 `cloudflare-gateway/` 目录：

```bash
cd cloudflare-gateway
npm install
npx wrangler login
```

### 1. 修改 `wrangler.toml` 基本信息
参考 `templates/cloudflare-wrangler.example.toml` 检查或按需修改 `[vars]`：
- `BOT_NAME`：AI 伙伴昵称（例如 `星伴`）
- `USER_NAME`：你的昵称（例如 `我`）
- `PUBLIC_BASE_URL`：你准备绑定的子域名，例如 `https://chat.your-domain.com`

### 2. 设置强随机访问密钥 `ACCESS_TOKEN`
先生成一个 32 字节以上的随机密钥（例如 PowerShell 或 Python）：

```bash
python -c "import secrets; print(secrets.token_urlsafe(32))"
```

将其写入 Cloudflare Worker 机密变量（**切勿明文提交到公开仓库**）：

```bash
npx wrangler secret put ACCESS_TOKEN
```

### 3. 一键部署并绑定自定义域名

```bash
npx wrangler deploy
```

部署完成后，在 Cloudflare 后台进入 **Workers & Pages → 你的 Worker (`astrchat-gateway`) → 设置 → 域和路由 → 添加 → 自定义域**，输入：

```text
chat.your-domain.com
```

Cloudflare 会自动签发免费 HTTPS 证书（约 1 分钟生效）。浏览器访问：

```text
https://chat.your-domain.com/api/v1/health
```

看到 `{"ok":true,"onebot_connected":false,"bridge_connected":false,"mode":"cloudflare-worker",...}` 即表示云端网关部署成功！

---

## 三、在运行 AstrBot 的电脑上部署 `AstrChat-Bridge`

> 本教程包的 `templates/` 目录已附带完整通用桥接文件：`astrbot_bridge.py`、`requirements.txt`、`bridge_config.example.json`、`start_bridge.bat`、`watchdog_bridge.ps1`、`astrchat-bridge.service`。

### 1. 准备配置
将 `templates/` 中的桥接文件复制到 AstrBot 所在电脑的固定目录（如 Windows 的 `D:\AstrChat-Bridge\` 或 Linux 的 `/opt/astrchat-bridge/`），把 `bridge_config.example.json` 重命名为 `bridge_config.json`，填入你的参数：

```json
{
  "cloud": {
    "base_url": "https://chat.your-domain.com",
    "token": "REPLACE_WITH_YOUR_RANDOM_TOKEN",
    "room_id": "default",
    "verify_tls": true
  },
  "onebot": {
    "ws_url": "ws://127.0.0.1:6199/ws",
    "ws_token": "",
    "bot_uin": 100000001,
    "bot_nickname": "AI 伙伴",
    "user_uin": 200000001,
    "user_nickname": "我",
    "heartbeat_interval_seconds": 15.0
  },
  "health": {
    "output_file": ""
  },
  "reconnect": {
    "min_seconds": 1.0,
    "max_seconds": 30.0
  }
}
```

- 如果你在 AstrBot 的 `aiocqhttp` 设置了 `ws_token`，填进 `onebot.ws_token`。
- 如果你使用健康监控插件，将插件读取的 `health.json` 完整路径填进 `health.output_file`（例如 `D:\AstrBot\data\plugin_data\health\health.json`）。

### 2. 启动桥接与验证连通
- **Windows**：双击 `start_bridge.bat`（首次会自动创建 `.venv` 并安装 `httpx` / `websockets`）。
  - 看到下面两行即彻底打通：
    - `Connected to local AstrBot (bot_uin=100000001)`
    - `Connected to Cloudflare Gateway (room=default)`
  - **推荐开机静默自启 + 断线自动拉起**：按 `Win + R` 输入 `shell:startup`，把 `watchdog_bridge.ps1` 的快捷方式（目标填 `powershell.exe -WindowStyle Hidden -ExecutionPolicy Bypass -File "D:\AstrChat-Bridge\watchdog_bridge.ps1"`）放进启动文件夹即可。
- **Linux (systemd 常驻)**：
  ```bash
  python3 -m venv .venv && .venv/bin/pip install -r requirements.txt
  sudo cp astrchat-bridge.service /etc/systemd/system/
  # 编辑 ExecStart / WorkingDirectory 路径后：
  sudo systemctl daemon-reload && sudo systemctl enable --now astrchat-bridge
  ```

### 3. 最终健康检查
再次访问 `https://chat.your-domain.com/api/v1/health`，看到：

```json
{"ok":true,"onebot_connected":true,"bridge_connected":true,"mode":"cloudflare-worker"}
```

说明 **AstrBot ⇄ Bridge ⇄ Cloudflare 云端网关** 已 24 小时打通！

---

## 四、获取一键配对链接（给手机/电脑 App 用）

用你刚才设置的 `ACCESS_TOKEN` 请求一次云端配对接口即可获得 `astrchat://pair?...` 一键配对串：

```bash
curl -H "Authorization: Bearer YOUR_ACCESS_TOKEN" https://chat.your-domain.com/api/v1/pairing
```

复制返回的 `uri`（`astrchat://pair?d=...`）去 [04-全端App安装与配对指南](./04-全端App安装与配对指南(Android-iOS-Windows).md) 粘贴即可秒连！
