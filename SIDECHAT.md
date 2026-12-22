# 临时划词追问（Sidechat）

本仓库是 [ccch1mneyyy/dsh-Go](https://github.com/ccch1mneyyy/dsh-Go) `v2.2.0` 的个人私有分支，新增「在主对话里划选一段文字或公式，开一个右侧临时对话追问，关闭即彻底丢弃」的功能。原项目主体许可证仍为 AGPL-3.0（`sdk/`、`examples/` 为 MIT，品牌素材不在 AGPL 范围内，详见原仓库 `LICENSE`、`ASSETS.md`）。

## 使用

1. 在 DSH 对话（`ChatScreen`）的助手回答或用户消息里，长按拖选文字、公式（可以跨行内公式和块级公式；同一条消息内的代码块、表格也属于同一条选区）。
2. 在玻璃选区工具栏里点「追问这段」。
3. 右侧滑出「临时会话 · 关闭即丢弃」面板。顶部显示选区引用卡，模型下拉可以临时切换；底部输入问题并发送。
4. 第一条问题会自动带上：【选中的片段】（含 `$…$` / `$$…$$` LaTeX 定界）、【所在段落/相邻公式】、【当前完整回答】、【对应原提问】。界面里的第一条用户气泡只显示你输入的问题。
5. 侧栏里可以继续追问；点右上角 X（或按系统返回）会先 fence 输入、取消进行中的生成、销毁主机侧临时会话，再关闭面板。
6. 临时会话不会出现在会话列表、搜索、session/control 或通知统计中，不写 JSONL，不写工作区注册表，不触发自动标题/自动恢复标记/投影缓存；模型切换不会改写新对话默认模型。

## 适用范围与已知边界

- 目前覆盖 **DSH 会话栈**的主对话：助手消息（Markdown，含公式/代码块/表格）和用户消息。外部 Agent 栈（Claude Code/Codex/ACP 的 `AgentChatScreen`）暂未接入；工具详情（`ToolDetail`/`LongTextWell`）、Peer/Hive 消息、思考正文不是 `MessageSelection`，目前还没有划词追问入口。
- 上下文定位是 best-effort：文字选区可定位到渲染后的原文段落；公式选择直接取 `val_latex_flutter` 的 TeX 源码。粗体公式可能带 `\boldsymbol{...}`；解析失败/流式未闭合的公式退回 `MathSource` 纯文本。定位不到时回退为整条当前回答。
- 首个回答片段上限 24000 字符（保留头尾并标注省略），段落预算 8000；选中片段始终保留。凭据按现有 `maskSecrets` 规则脱敏。
- 临时会话是完整 DSH 会话（Agent），只是不落盘。提示词明确要求“这是纯解释对话，不要调用任何工具或修改文件”，但主机若配置了可自动执行的工具仍属于主机策略范围。
- **远程模式要求主机也运行包含本分支引擎补丁的 DSH 引擎/DSH Go 版本。** App 打开面板前会做无副作用的 capability probe；对旧主机（官方 2.2.0 引擎）会显示“当前主机版本不支持临时追问，请升级主机端的 DSH Go/引擎”，不会创建任何持久会话。
- 已完成：Android 优先。iOS/鸿蒙未验证，未构建。

## 实现概要

### 引擎（基于 `@deepseek-ai/*@0.3.0-rc.2` 与仓库既有补丁链）

- `session/create` 新增可选 `ephemeral: true`：要求 minted id + `cwd`，禁止与 `workspaceId`/`sessionId` 同用（`session/ephemeral-options-conflict`）；不 attach workspace，不进持久化查询/列表。
- `SessionHeader`/`buildSessionHeader` 保留可选 `ephemeral` 元数据；`dsh-session-data-persisted.createData` 对 ephemeral 返回无 persistence handle 的纯内存 `PersistedSessionData`。
- `session/cancel` 新增可选 `dispose: true`：只对 ephemeral 生效；同步 discarding fence，拒绝后续 prompt/updateQueue/selectModel/rename/followup/steer，abort 并 `await AgentHandle.dispose()`。对普通 live 会话报 `gateway/bad-request` 且不触碰它；已丢弃的 ephemeral 重复 dispose 幂等返回 `{accepted:true}`；未存活且未丢弃报 `session/not-found`。
- `session/selectModel` 对 ephemeral 跳过 `saveSelection`，回执 `defaultSave:{status:'skipped', code:'settings/fixed-default'}`；普通会话行为不变。
- 隐藏：`session/list`、`search`、`session/control` baseline/broadcast、`api-session/added|removed|status|error|activity` 均跳过 ephemeral；`session-title`、`session-auto-resume`、`session-projection-cache`、`dsh-session-query` 的 live 枚举同步跳过。
- 更新补丁：`runtime/patches/dsh-session.diff`、`dsh-session-data-persisted.diff`（新增）、`dsh-api-session-controller.diff`、`dsh-session-title.diff`、`dsh-session-auto-resume.diff`、`dsh-session-projection-cache.diff`、`dsh-session-query.diff`、`series`、`pins.json`；`runtime/tests/sidechat-ephemeral.test.mjs`。

### Dart 客户端（`packages/dsh_client`）

- `createSession(..., bool ephemeral=false)`、`cancel(sessionId, {bool dispose=false})`；默认不发送新字段。
- `supportsEphemeralSessions({Duration timeout=15s})`：发送 `session/create {ephemeral:true, workspaceId:'__dsh_go_ephemeral_probe_<uuid>'}`。新主机返回 `session/ephemeral-options-conflict` → true；旧主机剥掉未知字段后返回 `workspace/not-found` → false；其他错误原样抛出。两端都不会建会话。
- 测试 `packages/dsh_client/test/ephemeral_session_api_test.dart`。

### App

- `app/lib/ui/chat/widgets/message_selection.dart`：新增内置「追问这段」工具栏项（`onAsk`）。
- `app/lib/ui/chat/render/markdown_math.dart`：`MathFormula` 的 `Math.tex` 用 `MathCopyFormat.delimitedLatex`，选区中公式保留 `$…$` / `$$…$$` 边界。
- `app/lib/state/sidechat_context.dart`：选区上下文装配纯函数（原问题/turn 定位、段落/相邻公式匹配、截断、脱敏、首条 prompt 组装）。
- `app/lib/state/sidechat_host.dart`：客户端 API 适配层。
- `app/lib/ui/chat/sidechat_panel.dart`：右侧非不透明 overlay、模型切换、流式渲染、停止、关闭清理；复用 `chatProvider(tempId)` 跟随临时会话，但发送/停止/关闭直接走 `DshClient`，不写主 composer、`currentSessionProvider`、`layoutPrefs` 或草稿。
- `app/lib/ui/chat/chat_list.dart`、`chat_screen.dart`、`widgets/assistant_message.dart`、`widgets/user_bubble.dart`：接线。
- l10n：`app/lib/l10n/parts/sidechat_*.arb` 已由 CI `Sidechat L10N Sync` 合并并生成 `app/lib/l10n/gen/*`。
- 测试 `app/test/state/sidechat_context_test.dart`（10 项）。

## 构建与安装

- `Sidechat APK` 手动 workflow 在 GitHub 托管 Ubuntu runner 上构建 arm64 APK：先 `runtime/build-runtime.sh arm64-v8a`（打上本分支引擎补丁），再 `tooling/build-apk.sh --no-companion --side ...`。
- `--side` 产物包名为 `io.github.ccch1mneyyy.dsh_app.test`、应用名「DSH Go 测试」，可以与手机上官方 DSH Go 并存安装，数据独立（需要重新连接主机）。没有维护者签名密钥，使用构建机的 debug key 签名；自用测试安装足够，后续升级若签名变化需要先卸载该测试包。
- 远程主机升级：把本分支的 `runtime/` 引擎补丁应用到主机上的 DSH 引擎并重启主机；主机版本未升级时 App 不会创建临时会话。

## 验证记录（GitHub Actions）

- 基线（官方 v2.2.0）：`Sidechat Flutter CI` 51008629886 通过；`Runtime` 51008413448 通过；`Sidechat Engine CI` 51009157552 通过。
- 引擎实现：`Sidechat Engine CI` 51012092256 通过（`sidechat-ephemeral.test.mjs` + `model-defaults.test.mjs`，真实 patched prefix）。
- Dart 客户端：`Sidechat Flutter CI` 51012688780 通过（`ephemeral_session_api_test.dart` 4 项 + `dart analyze`）。
- 合并后：`Sidechat Flutter CI` 51019201139 通过（`dart analyze`/`flutter analyze` 无问题、`l10n_merge --check` 通过；Dart client 4 项通过；app 选区/引用/渲染/上下文 7 个测试文件共 80 项通过）；`Sidechat Engine CI` 51015464608 通过；`Sidechat L10N Sync` 51013758605 通过。
- APK：`Sidechat APK` 最终构建记录见仓库 Actions（构建成功后补充 run id 与 SHA256）。
- **未做**：没有 Android 真机/模拟器冒烟（长按跨公式手势、系统返回/关闭清理、真实主机创建/销毁）；没有真实模型/远程主机 E2E（当前无可用 DSH 0.3.0-rc.2 主机环境与模型凭据）；没有运行全量 app 测试（只跑了与选区/引用/渲染相关的 7 个文件）。
