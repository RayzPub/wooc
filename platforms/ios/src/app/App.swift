import UIKit
import AVFoundation

@main
final class AppDelegate: UIResponder, UIApplicationDelegate {
    var window: UIWindow?
    private let live = LiveSession()
    private let workspace = WorkspaceController()
    private var prefix = ""
    private var key = ""

    func application(_ application: UIApplication,
                     didFinishLaunchingWithOptions options: [UIApplication.LaunchOptionsKey: Any]?) -> Bool {
        workspace.draft.liveButton.addTarget(self, action: #selector(toggle), for: .touchUpInside)
        workspace.draft.copyButton.addTarget(self, action: #selector(copyDraft), for: .touchUpInside)
        workspace.draft.settingsButton.addTarget(self, action: #selector(configure), for: .touchUpInside)
#if DEBUG && WOOC_DEMO && !targetEnvironment(simulator)
        let permission = UIButton(configuration: .tinted())
        permission.setTitle("麦克风授权", for: .normal)
        permission.addTarget(self, action: #selector(authorizeMic), for: .touchUpInside)
        workspace.draft.view.addSubview(permission)
#endif
        live.update = { [weak self] draft, status in
            guard let self else { return }
            self.workspace.apply(
                draft: self.prefix + draft,
                status: status,
                editing: !self.live.active,
                liveTitle: self.live.finishing ? "立即结束" : (self.live.active ? "停止 Live" : "开始 Live"),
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
        let alert = UIAlertController(title: "GPT Live", message: "请输入个人 OpenAI API Key，仅保留到应用进程退出。开启后麦克风音频和本轮草稿会发送至 OpenAI，按 API 用量计费。每次最多 3 分钟。", preferredStyle: .alert)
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
            self?.workspace.apply(
                draft: self?.workspace.draft.editor.text ?? "",
                status: "密钥已临时保存，点击「开始 Live」进行听写",
                editing: true,
                liveTitle: "开始 Live",
                settingsEnabled: true
            )
        })
        if !key.isEmpty {
            alert.addAction(UIAlertAction(title: "清除密钥", style: .destructive) { [weak self] _ in
                self?.key = ""
                self?.workspace.draft.guide.text = "已清除密钥"
                self?.workspace.companion.apply(status: "已清除密钥", draft: self?.workspace.draft.editor.text ?? "")
            })
        }
        window?.rootViewController?.present(alert, animated: true)
    }

    @objc private func toggle() {
        if live.active { live.finish(); return }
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
        workspace.companion.apply(status: status, draft: workspace.draft.editor.text)
    }

    @objc private func interrupted() { live.stop("音频中断，已停止") }
}
