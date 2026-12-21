# wooc 版本发布清单

每次发布从同一提交构建各平台安装包。只发布已完成验收的平台，并在发布说明中标明 Windows 预览版和 macOS 实验版的验证范围。

## 版本与文档

- [ ] 核对 [Cargo.toml](../Cargo.toml)、[Cargo.lock](../Cargo.lock) 和 [Info.plist](../platforms/macos/Info.plist) 的版本，递增 macOS 构建号。发布标签使用 `v<版本号>`。
- [ ] 对照[使用说明](../README.md)检查默认模型、费用提示和会话限制。设置界面有变化时，用 `settings_preview` 测试的模拟数据更新 [Windows 设置截图](settings.png)，检查截图中没有真实密钥和用户信息。
- [ ] 检查 `git status --short -uall`、`git diff --cached --check` 和待发布文件，排除凭据、录音、日志、调试文件及历史构建。

## 构建与验收

- [ ] 确认 [Windows](../.github/workflows/windows.yml) 和 [macOS](../.github/workflows/macos.yml) 工作流对应本次提交。默认测试不访问麦克风或云端；[可选测试](architecture.md#windows-可选测试)按项执行，真实 API 调用会产生费用。
- [ ] Windows x64：按[根目录构建步骤](../README.md#构建和测试)生成 `target/release/DesktopVoice.exe`。用 Chrome 和 Edge 打开[本地测试页](../tests/browser.html)，验证输入、改写、保留光标两侧原文，以及拒绝密码框和只读框。
- [ ] macOS：按[构建和验收说明](macos.md)检查 `dist/wooc-macos-<架构>.zip`、签名、麦克风和输入权限。分别记录 Apple Silicon 和 Intel 的实测情况。
- [ ] 手动检查密钥保存与删除、播放开关、停顿倒计时、改口和撤销。切换焦点应停止写入，结束口述不得发送消息，立即断开应取消下一轮预约。

## 分发

- [ ] 核实源码、图标和截图的分发授权，保留 [MIT 许可证](../LICENSE) 中的上游署名。用 `cargo metadata --locked --format-version 1` 核对依赖、标准库和工具链运行时，随包附上所需许可和版权声明。
- [ ] 在干净环境解压并启动最终包，验证升级和回退。记录文件名、系统版本、架构、SHA-256 和签名或公证状态。
- [ ] 在 [GitHub Releases](https://github.com/RayzPub/wooc/releases) 核对标签指向的提交、附件和校验值，写明主要变化、已知限制、回退方式及[安全报告渠道](../SECURITY.md)。
