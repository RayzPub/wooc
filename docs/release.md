# wooc 公开与发布清单

产品名为 **wooc**，Windows 程序名仍为 `DesktopVoice.exe`。简述：Windows 语音输入与改写工具，支持在当前输入框里口述、改口和撤销。`voice-core` 是 Rust 库名，版本号以 `rust/Cargo.toml` 为准。

## 首次公开源码前

- [ ] 核实名称与仓库地址可用性，确认源码、界面图标和截图的公开授权。现有 [MIT 许可证](../LICENSE) 署名为 `TailVoiceBridge contributors`，保留上游声明，核实新增代码的版权归属。
- [ ] 确定维护者与私密安全报告渠道，在托管平台启用后更新 [SECURITY.md](../SECURITY.md)。
- [ ] 用 `git status --short -uall` 逐项检查文件。首次暂存后用 `git diff --cached --stat` 和 `git diff --cached --check` 复核，另做密钥扫描和截图人工检查。排除本机路径、用户数据、录音、密钥、调试文件和二进制产物。
- [ ] 在干净 Windows x64 环境复现[构建和测试](../README.md#构建和测试)，核对默认模型权限、收费提示、单次时长限制与实际行为。

## 分发二进制前

- [ ] 根据实际链接内容收集许可证全文和版权声明，随包分发。用 `cargo metadata --manifest-path rust/Cargo.toml --locked --format-version 1` 核对依赖，特别留意 `unicode-ident` 的 Unicode-3.0 要求；同时检查标准库和工具链运行时。
- [ ] 核对版本、更新说明、已知限制和回退步骤。预览包只放单文件应用、许可证和发布文档。
- [ ] 手动验证密钥保存与删除、麦克风停止、焦点切换、撤销、取消与结束不发送。真实 API 测试需单独确认费用。
- [ ] 在干净机器试运行最终压缩包，公布 SHA-256 校验值和签名状态。
