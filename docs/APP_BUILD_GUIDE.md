# 夜绫手机端 App 编译、iPhone / 安卓安装与朋友配对指南

这份手册承接 [ASTRBOT_SETUP.md](./ASTRBOT_SETUP.md)，帮助你把 [app/](../app/) 编译成：
- **iPhone 版**（`.ipa`，无需 Mac，通过 GitHub Actions 云端打包，再用 **SideStore / AltStore** 装到你的 iPhone）；
- **Android 版**（`.apk`，直接发给朋友安装，扫码/粘贴一次即可连上）。

---

## 第一步：云端一键编译 iPhone `.ipa` 与 安卓 `.apk`

因为你在 Windows 上没有 Xcode，工作流文件 [build_mobile.yml](../.github/workflows/build_mobile.yml) 已为你配好双平台云端自动打包：

1. 在 GitHub 创建一个**私有仓库（Private Repo）**（避免别人看到代码习惯；实际密钥 `gateway_config.json` 已被 `.gitignore` 或切勿提交，推荐只把 `gateway/`、`app/`、`docs/`、`.github/` 推送过去，**不要提交 `gateway/gateway_config.json` 和 `gateway/gateway_data/`**）。
2. 在 `D:\Gemini\yeling_chat` 下执行：
   ```powershell
   git init
   git add .
   git status   # 确认 gateway_config.json 与 gateway_data 不会被提交！
   git commit -m "init yeling chat gateway and mobile app"
   git branch -M main
   git remote add origin <你的私有仓库地址>
   git push -u origin main
   ```
3. 打开 GitHub 仓库的 **Actions -> Build Yeling Chat Mobile Apps**，等待约 4~6 分钟：
   - **iPhone**：下载产物 **`YelingChat-iOS-unsigned-IPA`**（解压得到 `YelingChat-iOS-unsigned.ipa`）。
   - **安卓**：下载产物 **`YelingChat-Android-APK`**（解压得到 `app-release.apk`，可直接发给朋友）。

---

## 第二步：iPhone 安装（SideStore 免电脑续签方案）

1. 按 SideStore 官方教程一次性配置好 **SideStore + StikDebug/WireGuard 续签环境**（仅首次激活需要连电脑一次，以后 7 天续签直接在手机上一点即可，不需要电脑）。
2. 把 `YelingChat-iOS-unsigned.ipa` 传入 iPhone「文件」App，在 **SideStore -> My Apps -> `+`** 中导入安装。
3. （可选但推荐）App Store 安装 **Bark**，把你的 Bark 推送 URL 填入电脑 `gateway/gateway_config.json` 的 `push.bark_url`，以后杀后台或息屏也能收到夜绫的锁屏弹窗。

---

## 第三步：开启 SakuraFrp 穿透并给手机 / 朋友一键配对

1. 在 SakuraFrp 建立一条 **香港等非内地节点 TCP 隧道**，本地端口填 `8765`。
2. 在电脑上直接双击 [start_sakura.bat](../gateway/start_sakura.bat)，按提示输入 SakuraFrp 分配的域名和端口（例如 `hk.natfrp.cloud`、`23456`）。
3. 打开浏览器里的 `/debug`（或直接看网关终端打印）：
   - 复制 **`Pair URI`**（`yeling://pair?d=...`），在手机 App 首次引导页点 **“一键粘贴配对串”**；
   - 或在已连上的手机 **设置页** 直接出示 **配对二维码**，朋友的安卓手机打开 App 点 **“扫码导入”**，一步到位连上！

---

## 第四步：确认稳定后，把主力窗口从 QQ 正式迁到 App

当你用手机在外面 5G 下试跑确认聊天、图片/斗图、GPT-SoVITS 语音、引用回复、戳一戳、课表都满意后，只差把主动消息/定时关心切到新 App：

1. 在 AstrBot WebUI「陪伴小屋 -> 账号与窗口设置」把 **主窗口 (`primary_target_id`)** 设为你新 App 对应的 **`yeling_app` (`private-b1913eddd2b0dd6644c6`)**，把旧 QQ 窗口 (`session-5e88855159e5ceef7819f0fa`) 放到 `alias_target_ids`，模式选 **`primary`**。
2. 如开启了 Apple Watch 健康告警（`astrbot_plugin_body_monitor`），将其配置中的 `target_umo` 改为 `yeling_app:FriendMessage:200000001`。
3. 如使用电脑锁屏/课程提醒，确认 `plugin_data/astrbot_plugin_class_schedule/state.json` 中 `umo` 为 `yeling_app:FriendMessage:200000001`（向新 App 发任意一条消息即会自动刷新为该 UMO）。
