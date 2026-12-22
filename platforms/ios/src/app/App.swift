import UIKit
import AVFoundation
import Security

@main
final class AppDelegate: UIResponder, UIApplicationDelegate {
    var window: UIWindow?
    private let live = LiveSession(audio: NativeAudioSource())
    private let workspace = WorkspaceController()
    private var prefix = ""
    private var key = ""

    func application(_ application: UIApplication,
                     didFinishLaunchingWithOptions options: [UIApplication.LaunchOptionsKey: Any]?) -> Bool {
        key = KeyStore.load()
        workspace.draft.wave.addTarget(self, action: #selector(toggle), for: .touchUpInside)
        workspace.draft.copyButton.addTarget(self, action: #selector(copyDraft), for: .touchUpInside)
        workspace.draft.settingsButton.addTarget(self, action: #selector(configure), for: .touchUpInside)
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
            self.workspace.apply(
                draft: self.prefix + draft,
                status: status,
                editing: !self.live.active,
                phase: self.live.phase,
                caption: self.caption(for: self.prefix + draft),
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

    func makeRootViewController() -> UIViewController { workspace }

    func stopLiveForBackground() { live.stop("已切到后台，Live 已停止") }

#if DEBUG && WOOC_DEMO && !targetEnvironment(simulator)
    @objc private func authorizeMic() {
        guard !live.active else { return }
        AVAudioSession.sharedInstance().requestRecordPermission { [weak self] allowed in
            DispatchQueue.main.async {
                self?.workspace.draft.guide.text = allowed
                    ? "已授权。切到 wooc 键盘，在调试中点「麦克风 · 5 秒」测试音量。"
                    : "请在设置 → 隐私与安全性 → 麦克风中允许 wooc。"
            }
        }
    }
#endif
    @objc private func configure() {
        let alert = UIAlertController(
            title: "GPT Live",
            message: "请输入个人 OpenAI API Key，将加密保存在本机钥匙串并与 wooc 键盘共享。开启听写后，麦克风音频和本轮草稿会发送至 OpenAI，按 API 用量计费。每次最多 3 分钟。",
            preferredStyle: .alert
        )
        alert.addTextField {
            $0.isSecureTextEntry = true
            $0.placeholder = "OpenAI API Key"
            $0.autocapitalizationType = .none
            $0.autocorrectionType = .no
        }
        alert.addAction(UIAlertAction(title: "取消", style: .cancel))
        alert.addAction(UIAlertAction(title: "保存", style: .default) { [weak alert, weak self] _ in
            let value = alert?.textFields?.first?.text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            guard !value.isEmpty, value.utf8.allSatisfy({ (33...126).contains($0) }) else {
                self?.workspace.draft.guide.text = "请输入有效的 API Key"
                return
            }
            self?.key = value
            let saved = KeyStore.save(value)
            let status = saved == errSecSuccess
                ? "密钥已保存（主应用与键盘共用）。首次使用键盘听写请先点一次波形授权麦克风，并在系统设置开启键盘「允许完全访问」。"
                : "密钥已保存在主应用内存（共享钥匙串写入失败：\(saved)），轻点波形开始听写"
            let text = self?.workspace.draft.editor.text ?? ""
            self?.workspace.apply(
                draft: text,
                status: status,
                editing: true,
                phase: .idle,
                caption: text.isEmpty ? "轻点波形开始" : "轻点波形继续",
                settingsEnabled: true
            )
        })
        if !key.isEmpty {
            alert.addAction(UIAlertAction(title: "清除密钥", style: .destructive) { [weak self] _ in
                self?.key = ""
                KeyStore.delete()
                self?.workspace.draft.guide.text = "已清除密钥"
            })
        }
        window?.rootViewController?.present(alert, animated: true)
    }

    @objc private func toggle() {
        if live.active {
            if live.phase == .connecting || live.finishing { live.stop("已取消") }
            else { live.finish() }
            return
        }
        if key.isEmpty { key = KeyStore.load() }
        guard !key.isEmpty else { configure(); return }
        workspace.draft.editor.resignFirstResponder()
        prefix = workspace.draft.editor.text
        live.start(key: key)
    }

    @objc private func copyDraft() {
        guard !workspace.draft.editor.text.isEmpty else { return }
        UIPasteboard.general.string = workspace.draft.editor.text
        let status = live.active ? "已复制 · Live 仍在运行" : "已复制"
        workspace.draft.guide.text = status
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
