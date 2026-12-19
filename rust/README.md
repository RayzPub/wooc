# wooc 0.3.1 · GPT Live 语音输入

Windows x64 预览包解压后，先退出旧版，再打开 `DesktopVoice.exe`。程序独立运行。沿用当前用户的 DPAPI 密钥。设置中粘贴 OpenAI API Key，确认 GPT Live 模型后保存。已有密钥时留空可保留原密钥。后台编辑模型沿用已有配置，默认 `gpt-6-luna`。

单击悬浮球开始或结束口述，拖动可移动。右键 Windows 托盘里的小眼睛图标打开设置和退出菜单。连接时再点可取消。Windows 上处理最后一句时点击可预约下一轮，再点取消预约。

## 一边聊一边改

1. 开始口述：“澳大利亚的首都是悉尼。我们计划周三出发。”
2. 说“我刚才说的首都对吗？”回答短暂显示在悬浮球旁，默认通过系统输出设备播放 Live 语音。播放期间也可以直接插话或追问，无需唤醒词。托盘设置中可取消勾选「播放 Live 语音回复」。
3. 说“那就按你说的改过来，出发时间不要动”。纠正时只替换本轮正文中能唯一定位的片段，找不到或有重复时请补充上下文。发现误改可说“撤销”。模型依据对话和自身知识判断，没有联网核实，请检查重要事实。
4. 直接说“请大家记得带上护照。”即可继续追加。整版建议可通过「用这版」采纳。结束后不再管理本轮文字。

GPT Live 可以直接回答，也可以委托 Responses 编辑后端选工具。每次委托最多执行一个函数：`append_text`、`correct_text`、`rewrite_text`、`answer_user`、`suggest_text`、`adopt_suggestion`、`undo_edit` 或 `ignore_turn`。返回本轮写入结果、回答和建议供后续理解。没有发送、快捷键或操作其他窗口的工具。遇到歧义可以说“原样输入……”或“把刚才的……改成……”。

默认停顿约 12 秒自动结束，每轮最多 120 秒。设置里可调整接话积极性、停顿时间和强制结束时间。单轮上限为 3 分钟、20 次工具调用。口述和讨论均会将声音和本轮内容发往 OpenAI，按量计费。

**OpenCode Desktop（Windows Rune）**：点进底部消息输入框，取消选区，单击悬浮球，等它展开成带波浪的浅灰色胶囊再说话。可以直接改口或撤销。再次点击结束后自行发送。仅适配可写且能读取选区的 `prompt` 组合框；聊天记录、搜索框及内置终端不启用此通道。口述期间请勿换会话、移动光标或手动改字。

## 已接入

- Rust `provider` 构造 GPT Live 会话参数、编辑规则及工具定义。`editor` 检查正文、撤销历史、建议和采纳操作。只写单行、最多 40,000 UTF-8 字节，保留最近 16 次修改。
- Windows 程序直接链接 Rust 库。`src/desktop` 包含 UI、WinMM 录音、WebSocket 事件、凭据和 Win32/UIA 写入。校验焦点、范围和写回结果后才提交状态。

## 端与云的分工

语音理解和改写可继续在云端完成。客户端持有麦克风开关、当前输入连接、编辑版本、组合区间及撤销历史。云端只需本轮音频和必要的本轮内容；周围正文在本地校验。一次编辑失败即停止本轮，不推测删除长度，不重放上一次写入。结束组合只上屏，不发送消息。

当前预览版使用个人密钥直连。官方发行建议增加会话服务：登录后检查配额、设备并发和模型权限，服务端保管长期供应商密钥。支持受限临时凭证的协议可由服务端签发短期会话，客户端直连；其他协议由服务端中继。直连模式下要验证供应商是否支持强制用量限制，需要严格限额时用可计量、可断开的中继。明确披露音频路径，默认不记录原始音频、正文或密钥。

收到委托创建事件时记录编辑版本。函数调用按 ID 去重；若期间已修改或撤销，旧版本的操作会被拒绝。连续说话时模型仍可能误判意图，重要信息请核对。

## 当前范围：Windows 和 macOS

| 平台 | 系统接入 | 首要验收 |
| --- | --- | --- |
| Windows | 通过 Win32 和 UI Automation 校验输入框并写入本轮文字。 | 焦点切换、选区变化、浏览器和自绘编辑器 |
| macOS | [AppKit 宿主](macos/README.md)，通过辅助功能 API 校验和替换本轮范围，Audio Queue 录音及播放。 | 原生文本框、Safari、Electron 的选区和焦点校验 |

移动端仅预留 Rust 库接口。平台自主管理录音、权限、输入目标与生命周期。iOS 不进入当前开发、构建或验收范围。

Rust `Session` 可直接测试四种能力：`composition`、`verified`、`insert_only`、`blocked`。只追加仅适用于系统确认可输入且可绑定的目标。受保护或身份不明的目标应在打开麦克风前拒绝。组合模式中宿主负责自己持有的范围，收到 `Mark` 更新，收到 `Commit` 结束；外部中断时丢弃会话。Windows 和 macOS 均接入 `verified`。InputMethodKit 组合输入和官方会话服务尚未实现。

[InputMethodKit](https://developer.apple.com/documentation/inputmethodkit)

## 从本目录构建（Windows x64，Rust stable）

```powershell
cargo test --locked
cargo build --release --locked --bin DesktopVoice
.\target\release\DesktopVoice.exe
```

单独运行可选测试：`cargo test --locked --bin DesktopVoice native_window -- --ignored`。将过滤名换成 `format_supported` 可查询麦克风格式；`opencode` 会写入再清空已聚焦的空白 OpenCode 输入框；`live_fixture` 会使用本机密钥和 `DV_FIXTURES` 指定目录下的 `auto0.pcm` 至 `auto3.pcm`（24 kHz 单声道 PCM16），产生真实费用。不要批量运行忽略的测试。

macOS 目标的构建脚本还会编译 Objective-C 宿主，需要 Clang、归档工具和 macOS SDK。只安装 Rust 目标无法验证完整应用。参见 [macOS 构建与验收](macos/README.md)。
