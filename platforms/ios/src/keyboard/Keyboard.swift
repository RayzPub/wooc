import UIKit

#if !(DEBUG && WOOC_DEMO)
final class Keyboard: UIInputViewController {
    private static let pendingDraftKey = "wooc.keyboard.pendingDraft"

    private lazy var live = LiveSession(audio: WebAudioSource(hostView: view))
    private var draftText = ""
    private var prefix = ""
    private var statusMessage = ""
    private var hasStoredKey = false

    private let panel = UIStackView()
    private let statusLabel = UILabel()
    private let review = UIStackView()
    private let preview = UILabel()
    private let clearButton = UIButton(type: .system)
    private let writeButton = UIButton(type: .system)
    private let backspaceButton = UIButton(type: .system)
    private let voice = VoiceWave()

    private var keyboardHeight: NSLayoutConstraint?
    private var panelLeading: NSLayoutConstraint?
    private var panelTrailing: NSLayoutConstraint?

    private let accent = UIColor { $0.userInterfaceStyle == .dark
        ? UIColor(red: 0.34, green: 0.48, blue: 1, alpha: 1)
        : UIColor(red: 0.20, green: 0.32, blue: 0.87, alpha: 1) }
    private let surface = UIColor { $0.userInterfaceStyle == .dark
        ? UIColor(white: 0.22, alpha: 1) : .white }

    override func viewDidLoad() {
        super.viewDidLoad()
        hasDictationKey = true
        draftText = UserDefaults.standard.string(forKey: Self.pendingDraftKey) ?? ""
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

        let header = UIStackView(arrangedSubviews: [mark, brand, UIView(), backspaceButton])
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
        statusLabel.numberOfLines = 2
        statusLabel.lineBreakMode = .byTruncatingTail

        preview.numberOfLines = 3
        preview.font = .systemFont(ofSize: 15, weight: .medium)
        preview.textColor = .label
        preview.adjustsFontSizeToFitWidth = true
        preview.minimumScaleFactor = 0.85
        preview.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        clearButton.setImage(UIImage(systemName: "xmark.circle"), for: .normal)
        clearButton.tintColor = .secondaryLabel
        clearButton.accessibilityLabel = "清空"
        clearButton.addTarget(self, action: #selector(clearDraft), for: .touchUpInside)
        clearButton.widthAnchor.constraint(equalToConstant: 36).isActive = true

        writeButton.configuration = .filled()
        writeButton.tintColor = accent
        writeButton.setTitle("写入", for: .normal)
        writeButton.addTarget(self, action: #selector(commitDraft), for: .touchUpInside)
        writeButton.widthAnchor.constraint(equalToConstant: 68).isActive = true

        review.addArrangedSubview(preview)
        review.addArrangedSubview(clearButton)
        review.addArrangedSubview(writeButton)
        review.alignment = .center
        review.spacing = 6
        review.backgroundColor = surface
        review.layer.cornerRadius = 13
        review.isLayoutMarginsRelativeArrangement = true
        review.directionalLayoutMargins = .init(top: 6, leading: 12, bottom: 6, trailing: 6)

        voice.accessibilityIdentifier = "keyboard-live-wave"
        voice.addTarget(self, action: #selector(waveTapped), for: .touchUpInside)

        panel.axis = .vertical
        panel.spacing = 6
        panel.translatesAutoresizingMaskIntoConstraints = false
        for item in [header, statusLabel, review, voice] {
            panel.addArrangedSubview(item)
        }
        view.addSubview(panel)

        let height = view.heightAnchor.constraint(equalToConstant: 210)
        height.priority = .defaultHigh
        keyboardHeight = height

        let leading = panel.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 8)
        let trailing = panel.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -8)
        panelLeading = leading
        panelTrailing = trailing

        let reviewMinHeight = review.heightAnchor.constraint(greaterThanOrEqualToConstant: 52)
        reviewMinHeight.priority = UILayoutPriority(999)

        NSLayoutConstraint.activate([
            height,
            reviewMinHeight,
            header.heightAnchor.constraint(equalToConstant: 38),
            leading,
            trailing,
            panel.topAnchor.constraint(equalTo: view.topAnchor, constant: 2),
            panel.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -6)
        ])

        live.levelChanged = { [weak self] level in
            self?.voice.level = level
        }
        live.update = { [weak self] draft, status in
            guard let self else { return }
            self.draftText = self.prefix + draft
            self.persistDraft()
            self.statusMessage = status
            self.refresh()
        }

        refresh()
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        hasStoredKey = !KeyStore.load().isEmpty
        if !live.active {
            draftText = UserDefaults.standard.string(forKey: Self.pendingDraftKey) ?? draftText
        }
        refresh()
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        if live.active {
            live.stop("键盘已收起，草稿已保留")
        }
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
            statusMessage = "未设置 API Key，请先在 wooc 主应用右上角「密钥」中保存"
            refresh()
            return
        }
        prefix = draftText
        live.start(key: key)
    }

    @objc private func commitDraft() {
        let text = draftText
        guard !text.isEmpty else { return }
        if live.active {
            live.stop("已写入输入框")
        }
        textDocumentProxy.insertText(text)
        prefix = ""
        draftText = ""
        persistDraft()
        statusMessage = "已写入输入框"
        refresh()
    }

    @objc private func clearDraft() {
        guard !live.active, !draftText.isEmpty else { return }
        prefix = ""
        draftText = ""
        persistDraft()
        statusMessage = "已清空草稿"
        refresh()
    }

    @objc private func deleteBackwardTapped() {
        textDocumentProxy.deleteBackward()
    }

    private func persistDraft() {
        if draftText.isEmpty {
            UserDefaults.standard.removeObject(forKey: Self.pendingDraftKey)
        } else {
            UserDefaults.standard.set(draftText, forKey: Self.pendingDraftKey)
        }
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

        let hasDraft = !draftText.isEmpty
        review.isHidden = !hasDraft
        preview.text = draftText
        writeButton.isEnabled = hasDraft
        clearButton.isEnabled = hasDraft && !live.active

        let resolvedStatus = resolvedStatusText()
        statusLabel.text = resolvedStatus
        statusLabel.isHidden = resolvedStatus.isEmpty

        adaptToAvailableSpace()
    }

    private func resolvedStatusText() -> String {
        if !statusMessage.isEmpty {
            return statusMessage
        }
        if !hasFullAccess {
            return "需在系统设置中开启「允许完全访问」以使用跨应用语音听写"
        }
        if !hasStoredKey {
            return "请先在 wooc 主应用右上角「密钥」中保存 API Key"
        }
        return ""
    }

    private func waveCaption(for phase: VoiceWave.Phase) -> String {
        switch phase {
        case .idle:
            if !hasFullAccess { return "请开启「允许完全访问」" }
            if !hasStoredKey { return "请先在主应用设置密钥" }
            return draftText.isEmpty ? "轻点波形开始" : "轻点波形继续"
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
        let hasDraft = !draftText.isEmpty
        let hasStatus = !statusLabel.isHidden
        let base: CGFloat = (hasDraft ? 256 : 196) + (hasStatus ? 20 : 0)
        keyboardHeight?.constant = compact ? min(base, 176) : (wide ? base + 22 : base)

        var leading: CGFloat = 8
        var trailing: CGFloat = 8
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
        panelLeading?.constant = leading
        panelTrailing?.constant = -trailing
    }
}
#endif
