import UIKit

#if !(DEBUG && WOOC_DEMO)
final class Keyboard: UIInputViewController {
    private static let legacyPendingDraftKey = "wooc.keyboard.pendingDraft"

    private lazy var webAudio = WebAudioSource(hostView: view)
    private lazy var live = LiveSession(audio: webAudio, sourceTag: "KB")
    private var statusMessage = ""
    private var hasStoredKey = false

    private let panel = UIStackView()
    private let statusLabel = UILabel()
    private let backspaceButton = UIButton(type: .system)
    private let dismissButton = UIButton(type: .system)
    private let voice = VoiceWave()

    private var keyboardHeight: NSLayoutConstraint?
    private var panelLeading: NSLayoutConstraint?
    private var panelTrailing: NSLayoutConstraint?

    private let accent = UIColor { $0.userInterfaceStyle == .dark
        ? UIColor(red: 0.34, green: 0.48, blue: 1, alpha: 1)
        : UIColor(red: 0.20, green: 0.32, blue: 0.87, alpha: 1) }

    override func viewDidLoad() {
        super.viewDidLoad()
        hasDictationKey = true
        UserDefaults.standard.removeObject(forKey: Self.legacyPendingDraftKey)
        hasStoredKey = !KeyStore.load().isEmpty

        let mark = UIImageView(image: UIImage(systemName: "waveform"))
        mark.tintColor = accent
        mark.contentMode = .scaleAspectFit
        mark.widthAnchor.constraint(equalToConstant: 20).isActive = true

        let brand = UILabel()
        brand.text = "wooc"
        brand.font = .systemFont(ofSize: 18, weight: .bold)
        brand.setContentHuggingPriority(.required, for: .horizontal)
        brand.setContentCompressionResistancePriority(.required, for: .horizontal)

        backspaceButton.setImage(UIImage(systemName: "delete.left"), for: .normal)
        backspaceButton.tintColor = .label
        backspaceButton.accessibilityLabel = "退格"
        backspaceButton.addTarget(self, action: #selector(deleteBackwardTapped), for: .touchUpInside)
        backspaceButton.widthAnchor.constraint(equalToConstant: 40).isActive = true

        dismissButton.setImage(UIImage(systemName: "keyboard.chevron.compact.down"), for: .normal)
        dismissButton.tintColor = .label
        dismissButton.accessibilityLabel = "收起键盘"
        dismissButton.addTarget(self, action: #selector(dismissKeyboardTapped), for: .touchUpInside)
        dismissButton.widthAnchor.constraint(equalToConstant: 40).isActive = true

        let header = UIStackView(arrangedSubviews: [mark, brand, UIView(), backspaceButton, dismissButton])
        header.spacing = 6
        header.alignment = .center
        header.isLayoutMarginsRelativeArrangement = true
        header.directionalLayoutMargins = .init(top: 0, leading: 6, bottom: 0, trailing: 2)

        if needsInputModeSwitchKey {
            let globe = UIButton(type: .system)
            globe.setImage(UIImage(systemName: "globe"), for: .normal)
            globe.tintColor = .label
            globe.accessibilityLabel = "切换键盘"
            globe.addTarget(self, action: #selector(handleInputModeList(from:with:)), for: .allTouchEvents)
            globe.widthAnchor.constraint(equalToConstant: 44).isActive = true
            header.addArrangedSubview(globe)
        }

        statusLabel.font = .systemFont(ofSize: 13)
        statusLabel.textColor = .secondaryLabel
        statusLabel.numberOfLines = 1
        statusLabel.lineBreakMode = .byTruncatingTail
        statusLabel.setContentHuggingPriority(.required, for: .vertical)
        statusLabel.setContentCompressionResistancePriority(.required, for: .vertical)

        voice.accessibilityIdentifier = "keyboard-live-wave"
        voice.addTarget(self, action: #selector(waveTapped), for: .touchUpInside)

        panel.axis = .vertical
        panel.spacing = 6
        panel.translatesAutoresizingMaskIntoConstraints = false
        for item in [header, statusLabel, voice] {
            panel.addArrangedSubview(item)
        }
        view.addSubview(panel)

        let height = view.heightAnchor.constraint(equalToConstant: 216)
        height.priority = .defaultHigh
        keyboardHeight = height

        let leading = panel.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 8)
        let trailing = panel.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -8)
        panelLeading = leading
        panelTrailing = trailing

        NSLayoutConstraint.activate([
            height,
            header.heightAnchor.constraint(equalToConstant: 38),
            statusLabel.heightAnchor.constraint(equalToConstant: 22),
            leading,
            trailing,
            panel.topAnchor.constraint(equalTo: view.topAnchor, constant: 2),
            panel.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -6)
        ])

        live.levelChanged = { [weak self] level in
            self?.voice.level = level
        }
        live.commitEdit = { [weak self] current, target in
            self?.applyDirectEdit(from: current, to: target) ?? false
        }
        live.update = { [weak self] _, status in
            guard let self else { return }
            self.statusMessage = status
            self.refresh()
        }

        if hasFullAccess {
            webAudio.prepare()
        }
        refresh()
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        hasStoredKey = !KeyStore.load().isEmpty
        if hasFullAccess {
            webAudio.prepare()
        }
        refresh()
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        if live.active {
            live.stop("键盘已收起，听写已停止")
        }
        webAudio.teardown()
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        adaptToAvailableSpace()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        adaptToAvailableSpace()
    }

    @objc private func waveTapped() {
        if live.active {
            if live.phase == .connecting || live.finishing {
                live.stop("已取消")
            } else {
                live.finish()
            }
            return
        }
        guard hasFullAccess else {
            statusMessage = "请前往 系统设置 → 通用 → 键盘 → wooc 开启「允许完全访问」"
            refresh()
            return
        }
        let key = KeyStore.load()
        hasStoredKey = !key.isEmpty
        guard !key.isEmpty else {
            statusMessage = "未设置 API Key，请先在 wooc 主应用右上角「设置」中保存"
            refresh()
            return
        }
        var settings = KeyStore.loadSettings()
        settings.playReplies = false
        live.start(key: key, settings: settings)
    }

    private func applyDirectEdit(from current: String, to target: String) -> Bool {
        let patch = LiveTextPatch.diff(from: current, to: target)
        guard !patch.isEmpty else { return true }
        let before = textDocumentProxy.documentContextBeforeInput
        let ok = patch.canApply(beforeInput: before)
        LiveLog.shared.append(
            tag: "KB",
            "directEdit del=\(patch.deleteCount) ins=\(patch.inserted.count) canApply=\(ok) before_len=\(before?.count ?? -1)",
            flushNow: true
        )
        guard ok else {
            return false
        }
        for _ in 0..<patch.deleteCount {
            textDocumentProxy.deleteBackward()
        }
        if !patch.inserted.isEmpty {
            textDocumentProxy.insertText(patch.inserted)
        }
        return true
    }

    @objc private func deleteBackwardTapped() {
        textDocumentProxy.deleteBackward()
    }

    @objc private func dismissKeyboardTapped() {
        dismissKeyboard()
    }

    private func refresh() {
        let phase = live.phase
        voice.phase = phase
        if phase != .listening {
            voice.level = 0
        }
        let caption = waveCaption(for: phase)
        voice.caption.text = caption
        voice.accessibilityLabel = caption

        applyStatus(resolvedStatusText())
        adaptToAvailableSpace()
    }

    private func applyStatus(_ text: String) {
        let isStreaming = text.hasPrefix("听到 · ")
            || text.hasPrefix("整理 · ")
            || text.hasPrefix("助手 · ")
        if isStreaming {
            statusLabel.lineBreakMode = .byTruncatingHead
            statusLabel.adjustsFontSizeToFitWidth = false
        } else {
            statusLabel.lineBreakMode = .byTruncatingTail
            statusLabel.adjustsFontSizeToFitWidth = true
            statusLabel.minimumScaleFactor = 0.85
        }
        statusLabel.text = text
    }

    private func resolvedStatusText() -> String {
        if !statusMessage.isEmpty {
            return statusMessage
        }
        if !hasFullAccess {
            return "需在系统设置中开启「允许完全访问」以使用跨应用语音听写"
        }
        if !hasStoredKey {
            return "请先在 wooc 主应用右上角「设置」中保存 API Key"
        }
        return "已就绪 · 边说边实时写入输入框"
    }

    private func waveCaption(for phase: VoiceWave.Phase) -> String {
        switch phase {
        case .idle:
            if !hasFullAccess { return "请开启「允许完全访问」" }
            if !hasStoredKey { return "请先在主应用设置密钥" }
            return "轻点波形开始"
        case .connecting:
            return "连接中 · 轻点取消"
        case .listening:
            return "听写中 · 轻点结束"
        case .finishing:
            return "处理中 · 轻点结束"
        }
    }

    private func adaptToAvailableSpace() {
        let compact = traitCollection.verticalSizeClass == .compact
        let wide = view.bounds.width >= 700
        keyboardHeight?.constant = compact ? 168 : (wide ? 236 : 216)

        var leading: CGFloat = 8
        var trailing: CGFloat = 8
#if !WOOC_SDK_BELOW_27_1
        if #available(iOS 27.1, *) {
            for region in view.reservedRegions(kind: .division).filter(\.isActive)
                + view.reservedRegions(kind: .occlusion).filter(\.isActive) {
                let frame = region.frame
                if frame.width < frame.height {
                    if frame.midX < view.bounds.midX {
                        leading = max(leading, frame.maxX + 8)
                    } else {
                        trailing = max(trailing, view.bounds.maxX - frame.minX + 8)
                    }
                }
            }
        }
#endif
        panelLeading?.constant = leading
        panelTrailing?.constant = -trailing
    }
}
#endif
