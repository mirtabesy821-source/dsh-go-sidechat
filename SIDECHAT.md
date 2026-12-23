# 划词追问 · 侧边聊天（Sidechat）

## 使用

1. 在 DSH 主对话（`ChatScreen`）的助手回答或用户消息里，长按拖选文字、公式（支持跨行内/块级公式，同一条消息内的代码块与表格也属于同一选区）。
2. 精简后的选区工具栏只保留 **「复制」「追问这段」「更多」**（以及用户自行安装的原生插件 `message.actions`），屏蔽系统注入的第三方 `PROCESS_TEXT` 按钮。
3. 点 **「追问这段」** 后，自动打开原本的右侧 **「对话详情」** 边栏并切到标题栏旁的 **「侧边聊天」** 视图（宽屏为右侧栏、中屏为底部 sheet、手机端为独立页并支持在顶栏与「对话详情」互切）。
4. 第一条追问会自动带上：【选中的片段】（含 `$…$` / `$$…$$` LaTeX 定界）、【所在段落/相邻公式】、【当前完整回答】、【对应原提问】；界面中的用户气泡仅显示你输入的问题，凭据按 `maskSecrets` 脱敏。
5. 所有侧边聊天记录按主对话 ID 持久化保存在本机应用目录（`sidechat/<sessionKey>.json`），**关闭侧边栏、切换会话或重启 App 后均会保留**，且不会混入主会话列表。打开「侧边聊天」列表可查看该主对话下的全部记录、点进去继续追问（若上次主机侧临时会话已释放，会自动携带选区上下文与历史追问续聊），也支持按条删除。

## 适用范围与已知边界

- 覆盖 **DSH 会话栈**（`ChatScreen`）和 **外部 Agent 会话栈**（Antigravity / Codex / Claude Code / ACP 的 `AgentChatScreen`）：助手消息（Markdown，含公式/代码块/表格）与用户消息均支持划词追问，侧边聊天记录分别绑定各自对话持久化保存，统一通过已连接的 DSH 引擎回答。
- 侧边聊天记录保存在当前设备本地磁盘，不跨设备同步；对包含本仓库补丁的主机（含本机内置引擎）优先使用 `ephemeral: true` 隐身会话。
- 对未打补丁的官方远程主机（例如 Windows 版 DeepSeek Harness `0.3.0-rc.4` 等），App 会自动回退使用标准 `session/create` 并复用该侧边会话，同时将其从 App 左侧主对话列表与非提醒通知中自动隐藏。
- Android 优先构建与测试；iOS / 鸿蒙未构建、未验证。

## 实现概要

- **引擎与客户端**：沿用本分支 `runtime/patches/` 的 `ephemeral` 会话补丁与 `packages/dsh_client` 的 `supportsEphemeralSessions` / `createSession(ephemeral: true)` / `cancel(dispose: true)`。
- **持久化与状态**：`app/lib/state/sidechat_store.dart`（`SideChatStore` 原子 JSON 持久化、`SideChatController` 管理多条追问记录、流式回复、模型选择、并发发送锁与连接切换清理）、`app/lib/state/sidechat_context.dart`（上下文定位、截断、脱敏、首轮与续聊 prompt 组装）、`app/lib/state/math_syntax.dart`（纯 Dart 数学定界符扫描，避免 `state/` 反向依赖 `ui/`）。
- **UI 接线**：
  - `app/lib/ui/session/session_detail_page.dart`：在 `DetailPanelBar` / sheet / 手机页接入 `对话详情 | 侧边聊天` 切换。
  - `app/lib/ui/session/sidechat_sidebar_view.dart`：侧边聊天列表（支持按条删除确认）与详情续聊视图。
  - `app/lib/ui/chat/widgets/message_selection.dart`：精简选区工具栏。
  - `app/lib/ui/chat/chat_screen.dart`：`_ask` 直接暂存草稿并打开右侧边栏的「侧边聊天」。
  - `app/lib/l10n/parts/sidechat_*.arb`：已由 `python3 app/tool/l10n_merge.py` 合并并生成 `app/lib/l10n/gen/*`。

## 构建与安装（固定签名 + 应用内原地覆盖更新）

- `Sidechat APK` 手动 workflow 在 GitHub 托管 Ubuntu runner 上构建 arm64 并存测试包（`--side`，包名 `io.github.ccch1mneyyy.dsh_app.test`，名称「DSH Go 测试」）。
- **固定签名**：workflow 从仓库 Secrets（`ANDROID_KEYSTORE_BASE64`、`ANDROID_KEYSTORE_PASSWORD`、`ANDROID_KEY_ALIAS`、`ANDROID_KEY_PASSWORD`）读取固定发布证书并用 `apksigner` 校验，确保后续版本可直接覆盖安装，保留全部本地配置与 `sidechat/` 聊天记录。
- **应用内更新与增量补丁**：打包时通过 `--dart-define=DSH_UPDATE_REPO=<owner/repo>` 与 `--dart-define=DSH_UPDATE_MIRROR=` 将内置更新器指向本仓库 GitHub Releases（并保留 `ghfast.top` / `gh-proxy.com` 加速回退），发版时由 `tooling/release_assets.py` 自动生成 `update.json`、`SHA256SUMS` 与 `.dshdelta` 增量补丁。新版本发布后，在手机端 **设置 → 关于 → 检查更新** 即可一键原地升级（每次发版递增 `build_name`，例如 `2.2.0-sidechat.6` → `2.2.0-sidechat.7`）。
