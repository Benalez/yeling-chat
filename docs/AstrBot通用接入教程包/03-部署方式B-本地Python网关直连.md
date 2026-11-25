# 03 · 部署方式 B：本地 Python 网关直连（局域网 / VPS / 内网穿透）

如果你不想用 Cloudflare，或者你已经有一台自带公网 IP 的 Linux 云服务器（VPS）、Tailscale 虚拟局域网，可以直接运行项目内置的 **Python 本地网关 (`gateway/`)**。

---

## 一、环境准备与启动

确保电脑已安装 **Python 3.11+**，进入仓库的 `gateway/` 目录：

```bash
cd gateway
python -m venv .venv
# Windows PowerShell:
.\.venv\Scripts\Activate.ps1
# Linux / macOS:
# source .venv/bin/activate

pip install -r requirements.txt
```

直接启动网关（首次启动会自动生成强随机 Token、自签名 HTTPS 证书与默认配置文件）：

```bash
python run_gateway.py
```

启动后终端会打印：
- 本地 HTTPS 监听地址（默认 `https://<局域网IP>:8765`）
- `ACCESS_TOKEN` 与 TLS 证书 SHA-256 指纹
- **一键扫码配对二维码** 及 `astrchat://pair?d=...` 配对串

---

## 二、配置文件说明 (`gateway_config.json`)

首次运行后可在 `gateway_config.json` 中按需调整：

- **`gateway.host / port`**：默认 `0.0.0.0:8765`。
- **`gateway.public_base_url`**：如果你通过公网域名、Frp 或 Tailscale 暴露了端口，填写对外完整地址（例如 `https://your-vps.example.com:8765`），生成的配对二维码会自动使用该地址。
- **`gateway.health_mirror_file`**：填写 AstrBot 健康插件读取的 `health.json` 完整路径，收到小米手环 / Apple Watch 上报时自动双写镜像。
- **`onebot.ws_url / ws_token`**：指向本机 AstrBot 的 `ws://127.0.0.1:6199/ws`（与 [01-AstrBot端配置指南](./01-AstrBot端配置指南(OneBot-v11).md) 保持一致）。
- **`auth.access_token`**：自动生成的访问密钥，请妥善保管。

---

## 三、证书安全说明（TLS Pinning）

- 本地自签名 HTTPS 证书会生成唯一的 **SHA-256 指纹 (`pin`)**，已自动编入 `astrchat://pair?...` 配对串中。
- 客户端扫码或导入配对串后，只会信任这个精确的证书指纹，既免去了购买证书的麻烦，又防止中间人劫持。
- 如果你在公网 VPS 上配合 Nginx / Caddy 使用了受信任的 Let's Encrypt 证书，把 `pin` 留空即可走系统默认 HTTPS 校验证书。
