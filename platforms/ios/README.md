# wooc iOS

主应用支持 GPT Live 听写、改写、语音回复和复制正文。没有密钥时，点「开始 Live」会要求填写 API Key；空闲时也可以点「密钥」修改。密钥仅保留在主应用进程内。有草稿后才显示「复制」。开启 Live 会向 OpenAI 发送音频和本轮草稿，按 API 用量计费。

窗口按场景尺寸和水平尺寸类别布局，不读取 `UIScreen.main`。在 iOS 27.1 及以上，普通宽度的 iPhone Duo 内屏横屏为左侧预览、右侧输入，内屏竖屏为预览在上、输入在下；紧凑宽度的普通 iPhone 竖屏和合上的外屏只显示草稿。布局避开折叠区和摄像头遮挡。键盘高度随可用空间调整。iPhone Duo 模拟器需要 iOS 27.1 运行时。

普通 Debug 和 Release 构建中的键盘只提示用户在主应用中听写，尚未接入跨应用录音。键盘不会模拟听写或写入示例文本。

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
