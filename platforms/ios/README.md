# wooc iOS

主应用与系统键盘扩展均支持 GPT Live 听写与改写。主应用界面只保留草稿和波形：轻点波形开始，再点结束。没有密钥时，轻点波形会要求填写 API Key；空闲时也可以点「密钥」修改。API Key 加密保存在共享钥匙串（`$(AppIdentifierPrefix)org.wooc.shared`）中，供主应用与键盘扩展共用。有草稿后才显示「复制」。开启 Live 会向 OpenAI 发送音频和本轮草稿，按 API 用量计费。

窗口按可用尺寸布局，不读取 `UIScreen.main`。普通 iPhone 竖屏、合上的外屏，以及 iPhone Duo 内屏横屏和竖屏，都使用同一块草稿和波形。布局避开折叠区和摄像头遮挡。键盘高度随可用空间调整。iPhone Duo 模拟器需要 iOS 27.1 运行时。

## 跨应用键盘听写

系统键盘扩展通过在视图内嵌入隐藏 `WKWebView` 并调用 `navigator.mediaDevices.getUserMedia` 采集麦克风音频，重采样为 24 kHz 单声道 PCM16LE 后接入 GPT Live 会话。听写与改写结果实时显示在键盘草稿区，轻点「写入」通过 `insertText` 写入当前输入框（未写入的草稿会在键盘收起后暂留）。

真机安装 IPA 后的首次配置：

1. 打开 `wooc` 主应用，点右上角「密钥」保存 OpenAI API Key。
2. 在主应用轻点一次波形，完成系统麦克风权限授权。
3. 前往系统「设置 → 通用 → 键盘 → 键盘 → 添加新键盘」添加 `wooc`，再点进 `wooc` 开启「允许完全访问」。
4. 在任意应用输入框切换到 `wooc` 键盘，轻点波形开始口述，确认草稿后点「写入」。

## 构建和测试

在安装完整 Xcode 和 iOS 模拟器运行时的 Mac 上，进入 `platforms/ios` 目录后执行以下命令。

```sh
bash simulator.sh
swiftc src/app/LiveDraft.swift tests/main.swift -o ../../target/ios/wooc-live-test
../../target/ios/wooc-live-test
```

脚本使用仓库根目录下的 `target/ios/simulator/` 作为构建缓存，并导出 `dist/ios/simulator/wooc-ios-simulator.zip`。该包仅供模拟器使用。

使用 Xcode 的 Wooc scheme 运行 UI 测试。先在模拟器的「设置 → 通用 → 键盘 → 键盘 → 添加新键盘」启用 wooc，并在输入框中选中它。默认测试不需要密钥，也不会调用模型。

## 可选演示

仅在 Debug 构建显式设置 `SWIFT_ACTIVE_COMPILATION_CONDITIONS='DEBUG WOOC_DEMO'` 才启用模拟波形、固定草稿和麦克风调试面板。命令行示例如下。

```sh
xcodebuild -scheme Wooc -configuration Debug -destination "id=$DEVICE_ID" \
  SWIFT_ACTIVE_COMPILATION_CONDITIONS='DEBUG WOOC_DEMO' test
```

`DEVICE_ID` 取自 `xcrun simctl list devices available`。麦克风测试还需额外设置环境变量 `TEST_RUNNER_WOOC_MIC_TEST=1`。它只检查模拟器 WebKit 的模拟音源，不验证真实人声。
