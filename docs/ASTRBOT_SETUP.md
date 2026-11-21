# AstrBot 接入、夜绫记忆迁移与 SakuraFrp 配置指南

这份文档适用于**你当前正在运行的 AstrBot 实例**（也附带了给朋友独立部署时的通用说明）。

---

## 第一步：在 AstrBot 添加 `aiocqhttp` 平台实例

> **你当前运行中的实例参考**（`C:\srb\instances\cca7d4c0-8d61-444b-b755-203f8460bea6`）：
> - WebUI 控制台端口：每次由 `AstrBot Launcher` 启动时动态分配（如 `http://127.0.0.1:23263`）
> - 现有 QQ 平台实例 ID：`default_1905921298`（`qq_official`）

1. 打开你的 AstrBot 管理面板 -> **平台管理 -> 添加平台适配器 -> 选择 `aiocqhttp` (OneBot v11 反向 WebSocket)**。
2. 填写基础参数（保持本地回环，不把 `6199` 暴露到公网）：
   - **平台 ID (`id`)**：`yeling_app`（记住这个名字，下面几个插件也会用到）
   - **反向 WS 主机 (`ws_reverse_host`)**：`127.0.0.1`
   - **反向 WS 端口 (`ws_reverse_port`)**：`6199`
   - **反向 WS Token (`ws_reverse_token`)**：打开 [gateway_config.json](../gateway/gateway_config.json)，把里面已自动生成的 `onebot.ws_token` 复制填进去
3. **（可选）如果你希望在新 App 里直接用管理员指令**：在 AstrBot 系统配置的 `admins_id` 列表里追加 `"200000001"`（对应 `gateway_config.json` 里的 `onebot.user_uin`）。
4. 保存并启用该平台适配器。

---

## 第二步：启动 `yeling-gateway`

1. 直接双击 [start_gateway.bat](../gateway/start_gateway.bat) 启动网关。
2. 控制台显示 `Connected to AstrBot aiocqhttp` 且 AstrBot 日志显示 `aiocqhttp(OneBot v11) 适配器已连接` 即代表通道打通。
3. 浏览器打开网关打印的 `Debug UI` 地址（`https://127.0.0.1:8765/debug`，自签证书点“高级 -> 继续前往”即可），把 `gateway_config.json` 里的 `auth.access_token` 贴进去点连接，就能立刻测试对话、发图、GPT-SoVITS 语音（WAV）、引用和戳一戳。

---

## 第三步：夜绫记忆、课表、健康、工作区全套插件无缝衔接

为了保证你**新 App 拥有当前 QQ 上的全部功能**，请对照检查这几个插件配置：

### 1. 「我会永远陪着你」(`astrbot_plugin_private_companion`)
- 先在 `/debug` 里给夜绫发送一次任意消息（或通过「陪伴小屋 -> 账号与窗口设置」直接绑定），确认发现的新窗口（平台 `yeling_app`、Bot 账号 `100000001`、会话对象 `200000001`）。（若已存在旧绑定，单独发送 `"我会永远陪着你"` 会被插件静默跳过。）
- **多宿主（`multi` 模式）配置同步**：由于 `yeling_app` 使用独立的 `bot_id`（`bot-100000001`），仅关联 `WindowLink`（`role` 模式）时，角色档案、关系设置、回复/分段、语音设置、状态/天气（昆明）、感知与现实/屏幕权限等仍按 `(bot_id, role_id)` 独立存储，需在 WebUI API / 陪伴小屋内把 `yeling_app` 窗口的以上全部配置与 QQ 窗口对齐，并把 `expression_private_application_subject_ids` / `expression_private_source_subject_ids` 包含 `onebot-user:200000001`。
- **通过窗口关联 (`WindowLink`) 平滑过渡**：
  - **过渡试跑期**：把新窗口关联到你原来的 QQ 窗口（`default_1905921298`），关联模式选 `role`——共享夜绫角色绑定，两边窗口各自接收回复，QQ 主窗口不受影响。
  - **确认无误后挪为主力**：把 `WindowLink` 的主窗口切到 `yeling_app`（`private-b1913eddd2b0dd6644c6`），QQ 作为别名窗口并把模式设为 `primary`——此后夜绫的所有主动问候、日程联系等主动消息全部发往你的新 App。

### 2. 课表插件 (`astrbot_plugin_class_schedule`) & 工作区 (`astrbot_plugin_dsh_workspace`)
这两个插件的 `owner_user_ids` 都支持英文逗号分隔多个用户 ID！
- 打开插件配置，把 `owner_user_ids` 从原来的 QQ OpenID 改成：
  `93736A574600F2E04BBEC0AAAD6DF0E7,200000001`
- 这样 **QQ 和新 App 两边都能无缝查课表、调用工作区能力**。

### 3. Apple Watch 健康告警 (`astrbot_plugin_body_monitor`)
- 插件默认配置里有一项 `target_umo` 指向 `default_1905921298:FriendMessage:93736A574600F2E04BBEC0AAAD6DF0E7`。
- 试跑稳定准备彻底把主力迁到新 App 时，将它改为 `yeling_app:FriendMessage:200000001` 即可（由 `private_companion` 主动管道代发则跟随主窗口路由）。

### 4. 其他常用插件
- **GPT-SoVITS 语音 (`astrbot_plugin_gsv_control`)**：开箱直接兼容，`aiocqhttp` 会把生成的 WAV 语音转成 `base64://` 发给 Gateway，`/debug` 和后续手机 App 直接播放。
- **智能斗图 (`astrbot_plugin_smart_imagechat_hub`)**、**iCloud 日历 (`astrbot_plugin_icloud_calendar`)**、**分段/行动过滤 (`seg_fix` / `action_filter`)**：开箱直接兼容。
- **记忆插件 (`astrbot_plugin_memory_companion`)**：私聊记忆默认按窗口 `whitelist` 隔离，跨平台接入必须在 WebUI 记忆面板的 **ACL 规则**里添加互通规则：
  - `private:93736A574600F2E04BBEC0AAAD6DF0E7` -> `private:200000001`（`allow`）
  - `private:200000001` -> `private:93736A574600F2E04BBEC0AAAD6DF0E7`（`allow`，双向互通，确保两边新旧记忆都能互相召回）
  - `private:private_companion_v2:proactive:93736A574600F2E04BBEC0AAAD6DF0E7` -> `private:200000001`（`allow`，共享原 QQ 主动陪伴记忆）

---

## 第四步：开启 SakuraFrp 穿透（在学校远程访问）

1. 在 SakuraFrp 控制台完成实名认证。
2. 新建一条隧道：
   - **节点**：选择 **香港等非内地节点**（按 SakuraFrp 规则，非内地 TCP 隧道允许跑 HTTPS / WebSocket 且无需备案域名）
   - **隧道类型**：`TCP`
   - **本地地址**：`127.0.0.1`
   - **本地端口**：`8765`
3. 启动 SakuraFrp 客户端启用隧道后，记下控制台分配的公网地址和端口（例如 `hk-example.natfrp.cloud:23456`）。
4. 用下面方式启动 Gateway，即可在终端打印出包含公网地址与 TLS 指纹的**一键配对串**（方便直接发给你手机或朋友导入）：
   ```powershell
   start_gateway.bat --public-host hk-example.natfrp.cloud --public-port 23456
   ```
   *(此时你直接用手机浏览器在 5G 下打开 `https://hk-example.natfrp.cloud:23456/debug`，就能在学校远程和夜绫聊天测试了！)*

---

## 第五步：开启锁屏离线推送（iPhone Bark / Android ntfy）

当手机息屏或杀后台导致连接断开时，夜绫主动发消息会触发锁屏弹窗：
- **iPhone（Bark）**：
  1. 在 App Store 安装免费开源的 **Bark**，复制里面给你的专属 URL（形如 `https://api.day.app/你的Key`）。
  2. 填入 `gateway/gateway_config.json` 的 `push.bark_url` 后重启 Gateway。
  3. 在 `/debug` 点一下 **“测推送”** 验证锁屏弹窗。
- **朋友的 Android（ntfy）**：
  1. 在安卓手机安装 **ntfy** 并订阅一个只有自己知道的私密随机 Topic 名。
  2. 将 `push.ntfy_url`（如 `https://ntfy.sh`）和 `push.ntfy_topic` 填入配置即可。
