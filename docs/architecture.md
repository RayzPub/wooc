# wooc 技术架构与测试

安装、配置和构建命令见[项目首页](../README.md)。macOS 宿主需要 Clang、归档工具和 macOS SDK，详见 [macOS 构建与验收](macos.md)。

## 一轮口述

1. 平台宿主绑定当前输入框，保存原文和光标位置。原文只用于本地校验。`src/desktop/live.rs` 通过 WebSocket 发送麦克风音频，接收转写、回复和编辑事件。`ending.rs` 根据输入转写和声音活动计算等待时间，每轮另有固定时长上限。
2. `src/provider.rs` 配置 GPT Live 和 Responses 编辑模型。每次委托最多执行一个函数：`append_text`、`correct_text`、`rewrite_text`、`answer_user`、`suggest_text`、`adopt_suggestion`、`undo_edit` 或 `ignore_turn`。模型无法操作其他窗口或提交消息。
3. 创建委托时记录编辑版本，收到调用后按 ID 去重。`src/editor.rs` 拒绝过期操作，检查唯一匹配、单行和 40,000 字节限制，保留最近 16 次修改。只有宿主确认写入后才更新状态。工具结果包括本轮正文、回答和建议。写入失败即停止，不重放按键。

## 平台接入

桌面入口 `src/main.rs` 加载 `src/desktop/mod.rs`，按目标系统选择 `platforms/windows/src/mod.rs` 或 `platforms/macos/src/mod.rs`。平台提供输入框、音频和界面，共享会话通过 `Host` 接口调用它们。Windows 工具栏保留原有的 `voice_core::toolbar` 导出。

[iOS 工程](../platforms/ios/README.md) 独立编译。主应用位于 `platforms/ios/src/app/`，键盘扩展位于 `platforms/ios/src/keyboard/`。两者不依赖桌面端 Rust 运行时。

两个桌面宿主均使用 `Mode::Verified`，只管理从初始光标开始、本轮写入的文字。库还支持 `Composition`（宿主管理组合范围）、`InsertOnly`（只允许追加）和 `Blocked`（禁止写入）。

- Windows：`platforms/windows/src/field.rs` 使用 Win32 或 UI Automation 校验焦点、正文、选区和写入结果。OpenCode Desktop 仅接受 Rune 框架中可写的 `prompt` 组合框。`audio.rs` 使用 WinMM 录放音频。
- macOS：`platforms/macos/src/host.m` 管理 AppKit 界面，`platforms/macos/src/field.h` 使用辅助功能 API 校验和替换本轮范围，`platforms/macos/src/audio.h` 使用 Audio Queue。`platforms/macos/src/mod.rs` 连接原生宿主与 Rust。

## Windows 可选测试

在根目录运行 `cargo test --locked --bin DesktopVoice native_window -- --ignored` 可验证临时原生输入框。其他测试按名称单独选择，避免批量运行：

- `format_supported` 查询麦克风格式，`silent_playback` 打开默认输出设备播放静音。
- `opencode` 会写入并清空已聚焦的空白 OpenCode 提示框。
- `browser_fixture` 只用于 Chrome 或 Edge 中的 [本地测试页](../tests/browser.html)。运行前应将该页面置于前台，点进要测试的空白控件。测试会输入、改写并清空合成文字，也可检查密码框与只读框是否被拒绝。
- `live_fixture` 使用本机密钥和 `DV_FIXTURES` 指定目录下的 `auto0.pcm` 至 `auto3.pcm`（24 kHz 单声道 PCM16），会产生真实费用。
