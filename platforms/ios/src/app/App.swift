import UIKit
import AVFoundation

@main
final class AppDelegate: UIResponder, UIApplicationDelegate {
    var window: UIWindow?
    private let live = LiveSession()
    private let editor = UITextView()
    private let guide = UILabel()
    private let button = UIButton(configuration: .filled())
    private var prefix = ""
    private var key = ""

    func application(_ application: UIApplication,
                     didFinishLaunchingWithOptions options: [UIApplication.LaunchOptionsKey: Any]?) -> Bool {
        let window = UIWindow(frame: UIScreen.main.bounds)
        let page = UIViewController()
        page.view.backgroundColor = .systemGroupedBackground
        let title = UILabel()
        title.text = "wooc"
        title.font = .preferredFont(forTextStyle: .largeTitle)
        let header = UIStackView(arrangedSubviews: [title, UIView()])
#if DEBUG && WOOC_DEMO && !targetEnvironment(simulator)
        let permission = UIButton(configuration: .tinted())
        permission.setTitle("麦克风授权", for: .normal)
        permission.addTarget(self, action: #selector(authorizeMic), for: .touchUpInside)
        header.spacing = 8
        header.insertArrangedSubview(permission, at: 2)
#endif
        header.alignment = .center
        guide.numberOfLines = 3
        guide.font = .preferredFont(forTextStyle: .subheadline)
        guide.textColor = .secondaryLabel
        guide.text = "开启 Live 后可以听写、改口或提问。结束后可复制正文。"
        button.setTitle("开始 Live", for: .normal)
        button.addTarget(self, action: #selector(toggle), for: .touchUpInside)
        let copy = UIButton(configuration: .tinted())
        copy.setTitle("复制", for: .normal)
        copy.addTarget(self, action: #selector(copyDraft), for: .touchUpInside)
        let settings = UIButton(configuration: .gray())
        settings.setTitle("密钥", for: .normal)
        settings.addTarget(self, action: #selector(configure), for: .touchUpInside)
        let actions = UIStackView(arrangedSubviews: [button, copy, settings])
        actions.spacing = 8
        button.setContentHuggingPriority(.defaultLow, for: .horizontal)
        actions.heightAnchor.constraint(equalToConstant: 46).isActive = true
        live.update = { [weak self] draft, status in
            guard let self else { return }
            self.guide.text = status
            self.editor.isEditable = !self.live.active
            self.editor.text = self.prefix + draft
            self.button.setTitle(self.live.finishing ? "立即结束" : (self.live.active ? "停止 Live" : "开始 Live"), for: .normal)
            settings.isEnabled = !self.live.active
        }
        NotificationCenter.default.addObserver(self, selector: #selector(interrupted),
            name: AVAudioSession.interruptionNotification, object: nil)
        editor.font = .preferredFont(forTextStyle: .title3)
        editor.layer.cornerRadius = 14
        editor.accessibilityIdentifier = "draft"
        let stack = UIStackView(arrangedSubviews: [header, guide, editor, actions])
        stack.axis = .vertical
        stack.spacing = 16
        stack.translatesAutoresizingMaskIntoConstraints = false
        page.view.addSubview(stack)
        let margins = page.view.layoutMarginsGuide
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: margins.topAnchor, constant: 12),
            stack.leadingAnchor.constraint(equalTo: margins.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: margins.trailingAnchor),
            stack.bottomAnchor.constraint(equalTo: page.view.keyboardLayoutGuide.topAnchor, constant: -12)
        ])
        window.rootViewController = page
        window.makeKeyAndVisible()
        self.window = window
        return true
    }

#if DEBUG && WOOC_DEMO && !targetEnvironment(simulator)
    @objc private func authorizeMic() {
        guard !live.active else { return }
        AVAudioSession.sharedInstance().requestRecordPermission { [weak self] allowed in
            DispatchQueue.main.async {
                self?.guide.text = allowed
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
                self?.guide.text = "请输入有效的 API Key"
                return
            }
            self?.key = value
            self?.guide.text = "密钥已临时保存，点击「开始 Live」进行听写"
        })
        if !key.isEmpty {
            alert.addAction(UIAlertAction(title: "清除密钥", style: .destructive) { [weak self] _ in
                self?.key = ""
                self?.guide.text = "已清除密钥"
            })
        }
        window?.rootViewController?.present(alert, animated: true)
    }

    @objc private func toggle() {
        if live.active { live.finish(); return }
        guard !key.isEmpty else { configure(); return }
        editor.resignFirstResponder()
        prefix = editor.text
        live.start(key: key)
    }

    @objc private func copyDraft() {
        guard !editor.text.isEmpty else { return }
        UIPasteboard.general.string = editor.text
        guide.text = live.active ? "已复制 · Live 仍在运行" : "已复制"
    }

    @objc private func interrupted() { live.stop("音频中断，已停止") }
    func applicationDidEnterBackground(_ application: UIApplication) { live.stop("已切到后台，Live 已停止") }
}
