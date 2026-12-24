# AGENTS.md

本仓库包含 `wooc` 的多端实现：**Windows**、**macOS** 与 **iOS（独立主应用 + 系统键盘扩展）**。所有 Agent 在修改功能、协议、提示词或设置时，必须遵守以下多端对齐规范。

## 1. 核心约束：多端对齐（Windows / macOS / iOS）

桌面端（Windows、macOS）共享根目录 Rust 核心（`src/`），iOS 端独立使用 Swift 实现（`platforms/ios/src/`）。**禁止只更新桌面端而遗漏 iOS，或只在 iOS 修改行为而偏离桌面端。**

凡涉及以下任意变更，必须同步检查并更新全部三端（以及 iOS 主应用与键盘扩展两个 target）：

- 会话协议（`session.start`、`delegation`、工具列表与参数校验）
- 模型提示词（`FLOW`、`RULES`、接话策略 `policy`、静音回复指令）
- 默认模型 ID 与校验规则（Live 模型、编辑整理模型）
- 设置项、数值范围与默认值
- 停顿自动结束算法（句尾语境词表、自适应底噪音量判定、倒数 3 秒提示、继续说话取消）
- 结束收尾策略（停麦后补发静音帧触发 VAD、委派完成后尽快收敛、每轮硬超时强制断开）

如因平台能力限制需要保留差异，必须在第 3 节「刻意保留的平台差异」中写明原因。

## 2. 多端模块与配置对照表

以下参数以 [src/provider.rs](src/provider.rs) 和 [src/desktop/ending.rs](src/desktop/ending.rs) 为统一基准（Source of Truth）：

| 能力 / 设置项 | 统一默认值与范围 | 桌面端（Windows / macOS） | iOS 端（主应用 & 键盘） |
| --- | --- | --- | --- |
| GPT Live 模型 | 默认 `gpt-live-1.2`（需 `gpt-live` 开头） | `src/provider.rs` | `platforms/ios/src/shared/LiveSettings.swift` |
| 编辑整理模型 | 默认 `gpt-6-luna`；`delegation.responses.reasoning.effort` 对思考模型（`gpt-6*`/`gpt-5*`/`o3`/`o4`）统一传 `"low"`（兼顾速度与工具遵循率，避免 `"none"` 误调工具），非思考模型（如 `gpt-4.1-mini`）不传 `reasoning` | `src/provider.rs` | `platforms/ios/src/shared/LiveSettings.swift`、`platforms/ios/src/app/LiveDraft.swift` |
| 播放 Live 语音回复 | 默认 `true` | `src/provider.rs`、`src/desktop/live.rs` | 主应用按设置生效；键盘模式固定 `false` |
| 接话积极性（`reply_percent`） | `0–100%`，默认 `0%`；`0–33%` `low`（听写优先）、`34–66%` `medium`（结合上下文）、`67–100%` `high`（更快接话）；`acknowledgement_delay_ms = (100 - percent) * 8` | `src/provider.rs` | `LiveSettings.swift`、`LiveDraft.swift` |
| 停顿后自动结束（`idle_secs`） | `5–60 秒`，默认 `12 秒`（含语境词表与底噪判定） | `src/desktop/ending.rs`、`src/desktop/live.rs` | `platforms/ios/src/app/LiveEnding.swift`、`LiveSession.swift` |
| 每轮强制结束（`limit_secs`） | `30–180 秒`，默认 `120 秒`（从连接开始计时） | `src/desktop/live.rs` | `platforms/ios/src/app/LiveSession.swift` |
| 提示词与工具集合 | 8 个工具（`append_text` / `correct_text` / `rewrite_text` / `answer_user` / `suggest_text` / `adopt_suggestion` / `undo_edit` / `ignore_turn`） | `src/provider.rs`、`src/editor.rs` | `platforms/ios/src/app/LiveDraft.swift` |
| 设置 UI 与本地存储 | 密钥与阈值本地安全保存 | Windows: `platforms/windows/src/ui/preferences.rs`、`ui.rs`、`store.rs`<br>macOS: `platforms/macos/src/host.m` | `platforms/ios/src/app/SettingsViewController.swift`、`App.swift`、`platforms/ios/src/shared/KeyStore.swift`、`platforms/ios/src/keyboard/Keyboard.swift` |
| 本地诊断日志（`debug_log`） | 默认关闭（`false`），可在设置中按需开启；记录会话事件、工具/非工具返回、服务端错误与写入结果（绝不记录密钥与原始音频 PCM，自动滚动截断） | `src/desktop/log.rs`（Windows: `%LOCALAPPDATA%\wooc\wooc.log`；macOS: `~/Library/Logs/wooc/wooc.log`） | `platforms/ios/src/shared/LiveLog.swift`（OSLog + 共享钥匙串 16 KB 环形缓冲，可在主应用「设置 → 诊断日志」开关及查看/复制） |
| 个人词库与常用信息（纯语音管理 + 动态注入） | 两类条目：`terms`（专名/易错纠偏，上限 300 条）与 `snippets`（常用信息，上限 200 条，自动拦截 `sk-` 密钥），支持 `category`、`pinned`、`hits`、`last_used`；正常听写按「置顶 → 前台应用场景（桌面端）→ 使用热度」动态注入前 40 条热词（上限 2400 字），常用信息 ≤ 8 条直注、超过则自动切换为目录 + 本地 `lookup_snippet(label)` 按需检索，结束自动累计命中次数；语音管理模式提供 8 个工具（`upsert_term` / `upsert_snippet` / `save_clipboard` / `pin_item` / `search_memory` / `delete_item` / `answer_user` / `ignore_turn`），超过 30 条时自动切为摘要 + `search_memory` 检索 | `src/memory.rs`、`src/provider.rs`、`src/desktop/live.rs`<br>Windows: `platforms/windows/src/store.rs`、`mod.rs`、`ui/memory.rs`<br>macOS: `platforms/macos/src/mod.rs`（`~/Library/Application Support/wooc/memory.json`）、`host.m` | `platforms/ios/src/shared/LiveMemory.swift`、`KeyStore.swift`（共享钥匙串，主应用与键盘共用）、`platforms/ios/src/app/LiveDraft.swift`、`LiveSession.swift`、`MemoryViewController.swift` |

## 3. 刻意保留的平台差异（勿错误“抹平”）

- **iOS 键盘模式固定关闭语音回复**：`WoocKeyboard` 通过隐藏 `WKWebView` 采集麦克风，播放语音回复会干扰 WebKit 音频路由并增加多余延迟与费用。因此 `Keyboard.swift` 启动会话时强制 `settings.playReplies = false`，向模型下发静默指令，仅以文字展示回复；设置中的「播放 Live 语音回复」仅对独立主应用和桌面端生效。
- **iOS 主应用与键盘扩展仅通过共享钥匙串通信**：两个 target 共享 `keychain-access-groups`（`$(AppIdentifierPrefix)org.wooc.shared`），**未配置 App Group**。API Key 与 `LiveSettings` 统一走 `KeyStore` 共享钥匙串读写，不要擅自新增 App Group entitlement，以免导致现有真机描述文件签名失败。
- **iOS 主应用语音优先与点词微调**：主应用（`Workspace.swift`）空状态不展示空白输入框，仅呈现语音引导与底部 `VoiceWave`（点击空白不唤起键盘）；有正文后切入只读预览卡片（带清空/复制操作栏），仅在点击正文中的词时才精准落光标唤起键盘并同步隐藏底部 `VoiceWave` 让位；通过 `application(_:shouldAllowExtensionPointIdentifier:)` 禁用主应用内的 `.keyboard` 扩展，确保微调时默认唤起系统原生键盘而非套娃唤起 `WoocKeyboard`；收起键盘（「完成」/点击外部/下拉）后回到预览态并恢复波形。自定义键盘（`Keyboard.swift`）顶栏需保留「收起键盘」按钮。
- **iOS 键盘实时直写与防抖布局**：自定义键盘（`Keyboard.swift`）已对齐桌面端，直接通过 `UITextDocumentProxy` 实时写入目标输入框（无「草稿区 + 手动写入」按钮）；改口/改写/撤销时通过 `LiveTextPatch` 计算公共前缀，先用 `documentContextBeforeInput` 校验后缀匹配再局部 `deleteBackward()` + `insertText()`，光标变动时安全跳过并保持 `LiveDraft` 一致。主应用（`Workspace.swift`）与键盘状态栏均使用固定高度约束，流式状态（`听到 ·` / `整理 ·` / `助手 ·`）采用单行头部省略以消除换行抖动。
- **iOS 键盘 100ms 音频分片适配**：桌面端与 iOS 主应用约 ~40ms/帧，键盘 `WebAudioSource` 为 100ms（2400 samples @ 24kHz）/帧。`LiveEnding` 的持续音量与底噪平滑需按采样数归一（`>= 2880 samples` ≈ 120ms），确保单次敲击不会误取消倒计时。
- **收尾静音补发与快速收敛**：停麦进入收尾态后必须持续补发 24kHz 静音 PCM 帧触发服务端 VAD 截断；收尾阶段收到最后一次 `function_call` 写入后直接跳过第二轮 `response.item.create` / `response.create` 空转推理并在 0.25s 宽限后发送 `session.close` 结束（会话进行中的常规轮次仍须成对回传 `response.item.create` + `response.create` 以免服务端委派挂起）。
- **灰字即时预览与流式上屏**：实时展示 `session.input_transcript.delta`（灰字 Ghost Text）与 `response.function_call_arguments.delta`（`append_text` 清洗后流式增量）；iOS 主应用与键盘直接在草稿区行内渲染灰字预览（复制/写入仅使用已定稿正文），桌面端展示在悬浮状态气泡中而不污染第三方输入框。
- **启动建连与开麦并行预缓冲**：桌面端（`src/desktop/live.rs`）与 iOS 端（`LiveSession.swift`）均在点击后第一时间启动麦克风（Windows 先于 `Field::bind`）并暂存最多 ~15 秒前置 PCM（375 帧），待 `session.started` 到达后合并分块冲出；若未连上时用户已说完并点击结束，均保留缓冲录音待连上后自动冲出并收敛写入；iOS 复用无痕 `URLSession`（保留 DNS/TLS 会话恢复），iOS 键盘扩展在出现时预热隐藏 `WKWebView`（不提前调用 `getUserMedia`），收起键盘时彻底销毁。

## 4. 新增文件与提交前检查

- **iOS 工程文件同步**：在 `platforms/ios/src/` 新增 Swift 文件时，必须同步添加到 `platforms/ios/Wooc.xcodeproj/project.pbxproj` 对应 target（共享层与会话逻辑需同时加入 `Wooc` 和 `WoocKeyboard`，纯主应用 UI 仅加入 `Wooc`）。
- **桌面端检查**：
  ```powershell
  cargo fmt --check
  cargo test --locked
  ```
- **iOS 单元测试**（在 macOS 或本机 WSM 中执行 `platforms/ios` 目录下的命令）：
  ```sh
  swiftc src/shared/LiveSettings.swift src/shared/LiveMemory.swift src/app/LiveEnding.swift src/app/LiveDraft.swift tests/main.swift -o ../../target/ios/wooc-live-test
  ../../target/ios/wooc-live-test
  ```
- **iOS 签名 IPA 构建**（Windows 本机通过 WSM 构建到 `dist/ios/Wooc.ipa`）：
  ```powershell
  powershell -ExecutionPolicy Bypass -File .\platforms\ios\build-ipa-wsm.ps1
  ```
- **安全与隐私**：禁止提交 API Key、签名证书/描述文件、真实录音、聊天记录或未脱敏截图；默认测试不得发起真实网络/计费调用。

## 5. 版本发布与 Tag 维护

- **日常提交不触发打包**：GitHub Actions（[.github/workflows/release.yml](.github/workflows/release.yml)）仅在推送 `v*` 标签或手动触发 `workflow_dispatch` 时运行；日常开发与推送不得擅自打 tag。
- **发布由 Agent 全程执行**：当用户明确提出需要发布新版本时，由 Agent 按 [docs/release.md](docs/release.md) 完成版本号同步（`Cargo.toml`、`Cargo.lock`、`platforms/macos/Info.plist`）、提交推送以及 `v<版本号>` 标签创建与推送（不要要求用户手动执行 `git` 命令）。
- **平台范围**：GitHub Actions 负责打包发布 Windows x64（`wooc.exe`）与 macOS（`arm64` + `x86_64` zip）及 `SHA256SUMS.txt`；iOS 走 TestFlight 测试发布，不纳入该工作流。
