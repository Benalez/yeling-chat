# AstrChat — 通用型开源自托管 AI 伙伴客户端与云边网关框架

一个专为 **AstrBot（OneBot v11）** 与自托管 AI 陪伴体验设计的跨平台开源框架，**iOS 端优先打磨**（支持 SideStore / AltStore 无签名侧载），支持 **Cloudflare Workers + Durable Objects 云端网关** 或 **本地自托管 Python 网关**，任何人部署自己的后端后扫码即可接入使用。

## 核心特性

- **通用白标化 & App 内一站式配置**：零硬编码人设，支持多伙伴/多服务器/多房间 (`Room ID`) 切换；在 App 内即可修改双方昵称与头像、配置 Bark / ntfy 锁屏推送、自定义「快捷指令面板」按钮与主题配色。
- **iOS 优先体验**：
  - 毛玻璃顶栏与底栏、智能时间分段胶囊与紧凑连发气泡。
  - **气泡侧滑引用回复**（含 iOS 触觉反馈）、无感上拉加载历史、未读悬浮回底按钮。
  - **按住说话（上滑取消）+ 点击录音** 双模式，默认 AAC (`.m4a`) 高效压缩传输。
  - QQ 风格无边框紧凑贴纸、跨端同步自定义表情包、自定义 URL Scheme 深度唤醒（支持 `astrchat://` 及兼容旧版 `yeling://`）。
- **Cloudflare Workers 原生适配**：
  - `cloudflare-gateway/` 基于 **SQLite Durable Objects + WebSocket Hibernation API + Alarm 合并推送**，空闲 **0 时长计费**，Free 计划免绑卡即可运行（可选绑定 R2 桶扩展媒体容量）。
  - `bridge/` 跑在家里电脑上，主动出站连入 Cloudflare：无需暴露端口、支持 24 小时主动消息、自动将本机 GPT-SoVITS 语音与表情包文件去重上传至云端，并实时将 Apple Watch 健康数据落盘为本机 `health.json`。

## 目录结构

- `cloudflare-gateway/` — TypeScript 编写的 Cloudflare Workers + Durable Object 云网关（推荐部署方式）。
- `bridge/` — 家里电脑运行的轻量级 AstrBot ↔ Cloudflare 桥接守护进程。
- `app/` — Flutter 跨平台客户端源码（iOS 优先，同步支持 Android / Windows）。
- `gateway/` — 传统本地 Python FastAPI 网关（适合不想使用 Cloudflare、直接用 VPS / Docker / Cloudflare Tunnel 自建的用户，与云网关 API 100% 同步）。
- `docs/CLOUDFLARE_DEPLOY.md` — **Cloudflare 5 分钟部署与家里桥接指南**。
- `docs/ASTRBOT_SETUP.md` — AstrBot `aiocqhttp` 平台配置参考。
- `docs/APP_BUILD_GUIDE.md` — GitHub Actions 自动编译 iOS `.ipa` / Android `.apk` 指南。

## 快速开始

1. **云端部署（推荐）**：阅读 [docs/CLOUDFLARE_DEPLOY.md](docs/CLOUDFLARE_DEPLOY.md)，运行 `cd cloudflare-gateway && npm install && npm run deploy` 并绑定自定义域名。
2. **家里桥接**：配置 `bridge/bridge_config.json` 后运行 `bridge/start_bridge.bat` 连接本机 AstrBot `127.0.0.1:6199`。
3. **手机安装**：从 GitHub Actions 下载最新 `AstrChat-iOS-unsigned.ipa`（或 Android APK / Windows 客户端），填入域名与 Token 即可使用。

## 运行测试

```bash
# 1. Cloudflare Worker 网关类型检查、单元测试与构建预演
cd cloudflare-gateway && npm install && npm run typecheck && npm test && npm run dry-run

# 2. 家里桥接器测试
cd bridge && pip install -r requirements.txt && pytest -v

# 3. 本地 Python 网关测试
cd gateway && pip install -r requirements.txt && pytest -v

# 4. Flutter 客户端测试
cd app && flutter pub get && flutter analyze --no-fatal-infos && flutter test
```
