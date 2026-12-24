import UIKit
import AVFoundation
import Security

@main
final class AppDelegate: UIResponder, UIApplicationDelegate {
    var window: UIWindow?
    private let live = LiveSession(audio: NativeAudioSource())
    private let workspace = WorkspaceController()
    private var prefix = ""
    private var committedDraft = ""
    private var key = ""
    private var settings = LiveSettings()

    func application(_ application: UIApplication,
                     didFinishLaunchingWithOptions options: [UIApplication.LaunchOptionsKey: Any]?) -> Bool {
        key = KeyStore.load()
        settings = KeyStore.loadSettings()
        LiveLog.shared.setEnabled(settings.debugLog)
        workspace.draft.wave.addTarget(self, action: #selector(toggle), for: .touchUpInside)
        workspace.draft.copyButton.addTarget(self, action: #selector(copyDraft), for: .touchUpInside)
        workspace.draft.memoryButton.addTarget(self, action: #selector(openMemory), for: .touchUpInside)
        workspace.draft.settingsButton.addTarget(self, action: #selector(configure), for: .touchUpInside)
        workspace.draft.onClear = { [weak self] in
            self?.prefix = ""
            self?.committedDraft = ""
        }
#if DEBUG && WOOC_DEMO && !targetEnvironment(simulator)
        let permission = UIButton(configuration: .tinted())
        permission.setTitle("麦克风授权", for: .normal)
        permission.addTarget(self, action: #selector(authorizeMic), for: .touchUpInside)
        workspace.draft.view.addSubview(permission)
#endif
        live.levelChanged = { [weak self] level in
            self?.workspace.draft.setLevel(level)
        }
        live.update = { [weak self] draft, status in
            guard let self else { return }
            let combined = self.prefix + draft
            self.committedDraft = combined
            self.workspace.apply(
                draft: combined,
                preview: self.live.preview,
                status: status,
                editing: !self.live.active,
                phase: self.live.phase,
                caption: self.caption(for: combined),
                settingsEnabled: !self.live.active
            )
        }
        NotificationCenter.default.addObserver(self, selector: #selector(interrupted),
            name: AVAudioSession.interruptionNotification, object: nil)
        return true
    }

    func application(_ application: UIApplication, configurationForConnecting connectingSceneSession: UISceneSession,
                     options: UIScene.ConnectionOptions) -> UISceneConfiguration {
        UISceneConfiguration(name: "Default Configuration", sessionRole: connectingSceneSession.role)
    }

    /// Force the native iOS keyboard inside the main app so tapping a word to
    /// fine-tune never recursively opens the Wooc voice keyboard extension.
    func application(
        _ application: UIApplication,
        shouldAllowExtensionPointIdentifier extensionPointIdentifier: UIApplication.ExtensionPointIdentifier
    ) -> Bool {
#if DEBUG && WOOC_DEMO
        return true
#else
        if extensionPointIdentifier == .keyboard {
            return false
        }
        return true
#endif
    }

    func makeRootViewController() -> UIViewController { workspace }

    func stopLiveForBackground() { live.stop("已切到后台，Live 已停止") }

#if DEBUG && WOOC_DEMO && !targetEnvironment(simulator)
    @objc private func authorizeMic() {
        guard !live.active else { return }
        AVAudioSession.sharedInstance().requestRecordPermission { [weak self] allowed in
            DispatchQueue.main.async {
                self?.workspace.draft.setStatus(allowed
                    ? "已授权。切到 wooc 键盘，在调试中点「麦克风 · 5 秒」测试音量。"
                    : "请在设置 → 隐私与安全性 → 麦克风中允许 wooc。")
            }
        }
    }
#endif
    @objc private func openMemory() {
        guard !live.active else { return }
        workspace.draft.editor.resignFirstResponder()
        let controller = MemoryViewController(onOpenSettings: { [weak self] in
            self?.configure()
        })
        let nav = UINavigationController(rootViewController: controller)
        nav.modalPresentationStyle = .pageSheet
        window?.rootViewController?.present(nav, animated: true)
    }

    @objc private func configure() {
        guard !live.active else { return }
        if key.isEmpty { key = KeyStore.load() }
        settings = KeyStore.loadSettings()
        let controller = SettingsViewController(
            hasStoredKey: !key.isEmpty,
            settings: settings,
            onSave: { [weak self] result in
                guard let self else { return }
                var keyStatus: OSStatus?
                if let newKey = result.newKey {
                    self.key = newKey
                    keyStatus = KeyStore.save(newKey)
                }
                self.settings = result.settings
                LiveLog.shared.setEnabled(result.settings.debugLog)
                let settingsStatus = KeyStore.saveSettings(result.settings)
                let status: String
                if let keyStatus, keyStatus != errSecSuccess {
                    status = "设置已生效，密钥保存在主应用内存（共享钥匙串写入失败：\(keyStatus)）"
                } else if settingsStatus != errSecSuccess {
                    status = "设置已在主应用生效（共享钥匙串写入失败：\(settingsStatus)）"
                } else if self.key.isEmpty {
                    status = "阈值设置已保存，请填写 API Key 后开始听写"
                } else if result.newKey != nil {
                    status = "设置与密钥已保存（主应用与键盘共用）。首次使用键盘听写请先点一次波形授权麦克风，并在系统设置开启键盘「允许完全访问」。"
                } else {
                    status = "设置已保存（主应用与键盘共用），下一轮听写生效"
                }
                let text = self.workspace.draft.editor.text ?? ""
                self.workspace.apply(
                    draft: text,
                    status: status,
                    editing: true,
                    phase: .idle,
                    caption: text.isEmpty ? "轻点波形开始" : "轻点波形继续",
                    settingsEnabled: true
                )
            },
            onDeleteKey: { [weak self] in
                guard let self else { return }
                self.key = ""
                KeyStore.delete()
                self.workspace.draft.setStatus("已清除密钥")
            }
        )
        let nav = UINavigationController(rootViewController: controller)
        nav.modalPresentationStyle = .pageSheet
        window?.rootViewController?.present(nav, animated: true)
    }

    @objc private func toggle() {
        if live.active {
            if live.phase == .connecting || live.finishing { live.stop("已取消") }
            else { live.finish() }
            return
        }
        if key.isEmpty { key = KeyStore.load() }
        settings = KeyStore.loadSettings()
        guard !key.isEmpty else { configure(); return }
        workspace.draft.editor.resignFirstResponder()
        prefix = workspace.draft.editor.text
        live.start(key: key, settings: settings)
    }

    @objc private func copyDraft() {
        let text = live.active ? committedDraft : (workspace.draft.editor.text ?? "")
        guard !text.isEmpty else { return }
        UIPasteboard.general.string = text
        let status = live.active ? "已复制 · Live 仍在运行" : "已复制"
        workspace.draft.setStatus(status)
    }

    @objc private func interrupted() { live.stop("音频中断，已停止") }

    private func caption(for text: String) -> String {
        switch live.phase {
        case .idle: return text.isEmpty ? "轻点波形开始" : "轻点波形继续"
        case .connecting: return "连接中 · 轻点取消"
        case .listening: return "听写中 · 轻点结束"
        case .finishing: return "处理中 · 轻点结束"
        }
    }
}
