# Yeling Chat（夜绫专属远程聊天方案）

专为你的 AstrBot + 夜绫陪伴体系打造的远程私有聊天软件方案，支持 **iOS**、**Android**（方便朋友一键配置）以及 **非局域网远程访问（SakuraFrp / 自建云 FRP）**。

## 目录结构

- `gateway/` — Phase 1 本地聊天网关（已完成并测试通过）
  - 向下伪装 **OneBot v11** 反向 WebSocket 客户端连入 AstrBot 的 `aiocqhttp` 适配器，完整兼容 `astrbot_plugin_private_companion`、`livingmemory`、`smart_imagechat_hub`、`split_reply`、`typing_wait`、`interrupt_generating` 等全部插件。
  - 向上提供 **HTTPS + WSS** 接口（自动生成自签 TLS 证书及 SHA-256 指纹 Pinning）、SQLite 增量同步（`seq_id` 防丢主动消息）、媒体托管、以及 **Bark / ntfy 离线锁屏通知桥**。
  - 内置 `/debug` 浏览器联调页面，不编译手机 App 就能直接先用手机或电脑联调全部功能。
  - 每次启动打印 `Pair URI` 和 `Pair JSON`，方便你和朋友在手机端一键粘贴配对。
- `docs/ASTRBOT_SETUP.md` — AstrBot `aiocqhttp` 接入、夜绫记忆无缝共享与主力窗口迁移、SakuraFrp 隧道与 Bark 推送配置手册。
- `docs/APP_BUILD_GUIDE.md` — GitHub Actions 云端打包 iPhone `.ipa`（SideStore）+ 安卓 `.apk` 及朋友扫码导入完整教程。
- `app/` — （Phase 2 已搭建）Flutter 双端客户端源码（分段气泡、GPT-SoVITS 语音收发、图片/文件/表情包、引用定位、戳一戳、实时“正在输入”指示、课表快捷面板、TLS 指纹 Pinning、多配置与二维码/配对串一键导入）。
- `.github/workflows/build_mobile.yml` — 云端自动编译 Android `.apk` 与 iOS 未签名 `.ipa`（同时运行 Gateway `pytest` 与 `flutter test`）。

## 快速本地验证（Phase 1）

1. 双击运行 `gateway/start_gateway.bat`（首次会自动生成 `gateway/gateway_config.json` 与自签证书，并打印 `Token` 与 `Debug UI` 地址）。
2. 按 `docs/ASTRBOT_SETUP.md` 在你的 AstrBot 后台添加一个 `aiocqhttp` 平台实例（端口 `6199`）。
3. 浏览器打开网关打印的 `Debug UI` 地址（例如 `https://127.0.0.1:8765/debug`），粘贴 `Token` 即可测试和夜绫实时对话、发图、引用回复和戳一戳。

## 运行单元测试

```powershell
cd D:\Gemini\yeling_chat\gateway
.\.venv\Scripts\python.exe -m pytest -v
```
