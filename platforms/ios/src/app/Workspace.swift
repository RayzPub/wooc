import UIKit

/// Hosts the voice-first workspace and waveform control. The same single pane
/// is used on compact iPhone, Duo inner portrait, and Duo inner landscape.
final class WorkspaceController: UIViewController {
    let draft = DraftPaneController()

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemGroupedBackground
        addChild(draft)
        draft.view.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(draft.view)
        let safe = view.safeAreaLayoutGuide
        let maxWidth = draft.view.widthAnchor.constraint(lessThanOrEqualToConstant: 720)
        maxWidth.priority = .required
        let fillWidth = draft.view.widthAnchor.constraint(equalTo: safe.widthAnchor)
        fillWidth.priority = UILayoutPriority(999)
        NSLayoutConstraint.activate([
            draft.view.topAnchor.constraint(equalTo: safe.topAnchor),
            draft.view.bottomAnchor.constraint(equalTo: view.keyboardLayoutGuide.topAnchor),
            draft.view.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            draft.view.leadingAnchor.constraint(greaterThanOrEqualTo: safe.leadingAnchor),
            draft.view.trailingAnchor.constraint(lessThanOrEqualTo: safe.trailingAnchor),
            fillWidth,
            maxWidth
        ])
        draft.didMove(toParent: self)
    }

    func apply(draft text: String, preview: LivePreview = LivePreview(), status: String, editing: Bool,
               phase: VoiceWave.Phase, caption: String, settingsEnabled: Bool) {
        draft.apply(draft: text, preview: preview, status: status, editing: editing, phase: phase,
                    caption: caption, settingsEnabled: settingsEnabled)
    }
}

final class DraftPaneController: UIViewController, UITextViewDelegate, UIGestureRecognizerDelegate {
    let editor = UITextView()
    let guide = UILabel()
    let wave = VoiceWave()
    let copyButton = UIButton(configuration: .tinted())
    let clearButton = UIButton(configuration: .plain())
    let memoryButton = UIButton(configuration: .plain())
    let settingsButton = UIButton(configuration: .plain())
    private let doneEditingButton = UIButton(configuration: .filled())
    var onClear: (() -> Void)?

    private let titleLabel = UILabel()
    private let emptyHero = UIView()
    private let previewCard = UIView()
    private let cardDivider = UIView()
    private let cardActionBar = UIStackView()
    private let cardHintLabel = UILabel()
    private var guideHeight: NSLayoutConstraint?
    private var lastRenderedText = ""
    private var lastRenderedPreview = LivePreview()
    private var phase = VoiceWave.Phase.idle
    private var isEditingText = false

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemGroupedBackground

        titleLabel.text = "wooc"
        titleLabel.font = .preferredFont(forTextStyle: .largeTitle)
        titleLabel.adjustsFontForContentSizeCategory = true

        var memoryCfg = UIButton.Configuration.plain()
        memoryCfg.title = "词库"
        memoryCfg.contentInsets = NSDirectionalEdgeInsets(top: 8, leading: 6, bottom: 8, trailing: 6)
        memoryButton.configuration = memoryCfg
        memoryButton.accessibilityLabel = "词库与常用信息"
        memoryButton.accessibilityIdentifier = "open-memory"
        memoryButton.setContentHuggingPriority(.required, for: .horizontal)
        memoryButton.setContentCompressionResistancePriority(.required, for: .horizontal)

        var settings = UIButton.Configuration.plain()
        settings.title = "设置"
        settings.contentInsets = NSDirectionalEdgeInsets(top: 8, leading: 6, bottom: 8, trailing: 0)
        settingsButton.configuration = settings
        settingsButton.accessibilityLabel = "设置"
        settingsButton.setContentHuggingPriority(.required, for: .horizontal)
        settingsButton.setContentCompressionResistancePriority(.required, for: .horizontal)

        var doneCfg = UIButton.Configuration.filled()
        doneCfg.title = "完成"
        doneCfg.cornerStyle = .capsule
        doneCfg.buttonSize = .small
        doneEditingButton.configuration = doneCfg
        doneEditingButton.isHidden = true
        doneEditingButton.accessibilityIdentifier = "header-done-editing"
        doneEditingButton.addTarget(self, action: #selector(dismissKeyboard), for: .touchUpInside)
        doneEditingButton.setContentHuggingPriority(.required, for: .horizontal)
        doneEditingButton.setContentCompressionResistancePriority(.required, for: .horizontal)

        NSLayoutConstraint.activate([
            memoryButton.widthAnchor.constraint(greaterThanOrEqualToConstant: 44),
            memoryButton.heightAnchor.constraint(greaterThanOrEqualToConstant: 44),
            settingsButton.widthAnchor.constraint(greaterThanOrEqualToConstant: 44),
            settingsButton.heightAnchor.constraint(greaterThanOrEqualToConstant: 44)
        ])

        let header = UIStackView(arrangedSubviews: [titleLabel, UIView(), memoryButton, settingsButton, doneEditingButton])
        header.alignment = .center
        header.spacing = 6

        guide.numberOfLines = 2
        guide.lineBreakMode = .byTruncatingTail
        guide.font = .preferredFont(forTextStyle: .subheadline)
        guide.adjustsFontForContentSizeCategory = true
        guide.textColor = .secondaryLabel
        guide.text = "轻点下方波形开始口述，说完后轻点正文任意词可微调。"
        let fixedGuideHeight = guide.heightAnchor.constraint(
            equalToConstant: Self.fixedGuideHeight(for: guide.font)
        )
        guideHeight = fixedGuideHeight
        fixedGuideHeight.isActive = true

        buildEmptyHero()
        buildPreviewCard()

        let contentHost = UIView()
        contentHost.setContentHuggingPriority(.defaultLow, for: .vertical)
        contentHost.setContentCompressionResistancePriority(.defaultLow, for: .vertical)
        contentHost.heightAnchor.constraint(greaterThanOrEqualToConstant: 140).isActive = true
        emptyHero.translatesAutoresizingMaskIntoConstraints = false
        previewCard.translatesAutoresizingMaskIntoConstraints = false
        contentHost.addSubview(emptyHero)
        contentHost.addSubview(previewCard)
        NSLayoutConstraint.activate([
            emptyHero.topAnchor.constraint(equalTo: contentHost.topAnchor),
            emptyHero.leadingAnchor.constraint(equalTo: contentHost.leadingAnchor),
            emptyHero.trailingAnchor.constraint(equalTo: contentHost.trailingAnchor),
            emptyHero.bottomAnchor.constraint(equalTo: contentHost.bottomAnchor),

            previewCard.topAnchor.constraint(equalTo: contentHost.topAnchor),
            previewCard.leadingAnchor.constraint(equalTo: contentHost.leadingAnchor),
            previewCard.trailingAnchor.constraint(equalTo: contentHost.trailingAnchor),
            previewCard.bottomAnchor.constraint(equalTo: contentHost.bottomAnchor)
        ])

        let tapOutside = UITapGestureRecognizer(target: self, action: #selector(dismissKeyboard))
        tapOutside.cancelsTouchesInView = false
        tapOutside.delegate = self
        view.addGestureRecognizer(tapOutside)

        wave.accessibilityIdentifier = "live-wave"
        wave.caption.text = "轻点波形开始"
        wave.accessibilityLabel = wave.caption.text
        wave.heightAnchor.constraint(equalToConstant: 128).isActive = true

        let stack = UIStackView(arrangedSubviews: [header, guide, contentHost, wave])
        stack.axis = .vertical
        stack.spacing = 14
        stack.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(stack)
        let safe = view.safeAreaLayoutGuide
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: safe.topAnchor, constant: 8),
            stack.leadingAnchor.constraint(equalTo: safe.leadingAnchor, constant: 16),
            stack.trailingAnchor.constraint(equalTo: safe.trailingAnchor, constant: -16),
            stack.bottomAnchor.constraint(equalTo: view.keyboardLayoutGuide.topAnchor, constant: -10)
        ])

        syncPresentation(animated: false)
    }

    private func buildEmptyHero() {
        let badge = UIView()
        badge.backgroundColor = UIColor.tintColor.withAlphaComponent(0.10)
        badge.layer.cornerRadius = 32
        badge.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            badge.widthAnchor.constraint(equalToConstant: 64),
            badge.heightAnchor.constraint(equalToConstant: 64)
        ])

        let iconConfig = UIImage.SymbolConfiguration(pointSize: 26, weight: .medium)
        let icon = UIImageView(image: UIImage(systemName: "waveform", withConfiguration: iconConfig))
        icon.tintColor = .tintColor
        icon.translatesAutoresizingMaskIntoConstraints = false
        badge.addSubview(icon)
        NSLayoutConstraint.activate([
            icon.centerXAnchor.constraint(equalTo: badge.centerXAnchor),
            icon.centerYAnchor.constraint(equalTo: badge.centerYAnchor)
        ])

        let headline = UILabel()
        headline.text = "开口就写，改口就改"
        headline.font = .preferredFont(forTextStyle: .title2)
        headline.adjustsFontForContentSizeCategory = true
        headline.textColor = .label
        headline.textAlignment = .center

        let sub = UILabel()
        sub.text = "无需打字 · 说完后点正文任意词可唤起系统键盘微调"
        sub.font = .preferredFont(forTextStyle: .footnote)
        sub.adjustsFontForContentSizeCategory = true
        sub.textColor = .secondaryLabel
        sub.textAlignment = .center
        sub.numberOfLines = 0

        let tipCard = UIStackView()
        tipCard.axis = .vertical
        tipCard.spacing = 8
        tipCard.isLayoutMarginsRelativeArrangement = true
        tipCard.directionalLayoutMargins = NSDirectionalEdgeInsets(top: 14, leading: 16, bottom: 14, trailing: 16)
        tipCard.backgroundColor = .secondarySystemGroupedBackground
        tipCard.layer.cornerRadius = 14

        for sample in [
            "「明天下午三点开会，不对，改成五点」",
            "「帮我把语气改得更客气一点」",
            "「把我的个人邮箱写进去」"
        ] {
            let line = UILabel()
            line.text = sample
            line.font = .preferredFont(forTextStyle: .callout)
            line.adjustsFontForContentSizeCategory = true
            line.textColor = .secondaryLabel
            line.numberOfLines = 0
            tipCard.addArrangedSubview(line)
        }

        let badgeRow = UIView()
        badgeRow.translatesAutoresizingMaskIntoConstraints = false
        badgeRow.addSubview(badge)
        NSLayoutConstraint.activate([
            badge.centerXAnchor.constraint(equalTo: badgeRow.centerXAnchor),
            badge.topAnchor.constraint(equalTo: badgeRow.topAnchor),
            badge.bottomAnchor.constraint(equalTo: badgeRow.bottomAnchor)
        ])

        let box = UIStackView(arrangedSubviews: [badgeRow, headline, sub, tipCard])
        box.axis = .vertical
        box.spacing = 12
        box.setCustomSpacing(18, after: sub)
        box.translatesAutoresizingMaskIntoConstraints = false
        emptyHero.addSubview(box)
        NSLayoutConstraint.activate([
            box.centerYAnchor.constraint(equalTo: emptyHero.centerYAnchor),
            box.leadingAnchor.constraint(equalTo: emptyHero.leadingAnchor),
            box.trailingAnchor.constraint(equalTo: emptyHero.trailingAnchor),
            box.topAnchor.constraint(greaterThanOrEqualTo: emptyHero.topAnchor, constant: 8),
            box.bottomAnchor.constraint(lessThanOrEqualTo: emptyHero.bottomAnchor, constant: -8)
        ])
    }

    private func buildPreviewCard() {
        previewCard.backgroundColor = .secondarySystemGroupedBackground
        previewCard.layer.cornerRadius = 16
        previewCard.clipsToBounds = true

        editor.font = .preferredFont(forTextStyle: .title3)
        editor.adjustsFontForContentSizeCategory = true
        editor.textContainerInset = UIEdgeInsets(top: 14, left: 12, bottom: 14, right: 12)
        editor.accessibilityIdentifier = "draft"
        editor.backgroundColor = .clear
        editor.isEditable = false
        editor.isSelectable = true
        editor.keyboardDismissMode = .interactive
        editor.inputAccessoryView = makeKeyboardToolbar()
        editor.delegate = self

        let tapToEdit = UITapGestureRecognizer(target: self, action: #selector(handlePreviewTap(_:)))
        tapToEdit.cancelsTouchesInView = false
        tapToEdit.delegate = self
        editor.addGestureRecognizer(tapToEdit)

        cardDivider.backgroundColor = .separator
        cardDivider.heightAnchor.constraint(equalToConstant: 0.5).isActive = true

        cardHintLabel.text = "轻点文字可微调"
        cardHintLabel.font = .preferredFont(forTextStyle: .caption1)
        cardHintLabel.adjustsFontForContentSizeCategory = true
        cardHintLabel.textColor = .tertiaryLabel

        var clearCfg = UIButton.Configuration.plain()
        clearCfg.title = "清空"
        clearCfg.baseForegroundColor = .secondaryLabel
        clearCfg.buttonSize = .small
        clearButton.configuration = clearCfg
        clearButton.accessibilityIdentifier = "clear-draft"
        clearButton.addTarget(self, action: #selector(clearTapped), for: .touchUpInside)

        var copyCfg = UIButton.Configuration.tinted()
        copyCfg.title = "复制"
        copyCfg.buttonSize = .small
        copyButton.configuration = copyCfg
        copyButton.accessibilityIdentifier = "copy-draft"

        cardActionBar.axis = .horizontal
        cardActionBar.alignment = .center
        cardActionBar.spacing = 8
        cardActionBar.isLayoutMarginsRelativeArrangement = true
        cardActionBar.directionalLayoutMargins = NSDirectionalEdgeInsets(top: 8, leading: 14, bottom: 8, trailing: 10)
        cardActionBar.addArrangedSubview(cardHintLabel)
        cardActionBar.addArrangedSubview(UIView())
        cardActionBar.addArrangedSubview(clearButton)
        cardActionBar.addArrangedSubview(copyButton)

        let cardStack = UIStackView(arrangedSubviews: [editor, cardDivider, cardActionBar])
        cardStack.axis = .vertical
        cardStack.translatesAutoresizingMaskIntoConstraints = false
        previewCard.addSubview(cardStack)
        NSLayoutConstraint.activate([
            cardStack.topAnchor.constraint(equalTo: previewCard.topAnchor),
            cardStack.leadingAnchor.constraint(equalTo: previewCard.leadingAnchor),
            cardStack.trailingAnchor.constraint(equalTo: previewCard.trailingAnchor),
            cardStack.bottomAnchor.constraint(equalTo: previewCard.bottomAnchor)
        ])
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        guideHeight?.constant = Self.fixedGuideHeight(for: guide.font)
        view.setNeedsLayout()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        avoidReservedRegions()
    }

    func apply(draft text: String, preview: LivePreview = LivePreview(), status: String, editing: Bool,
               phase: VoiceWave.Phase, caption: String, settingsEnabled: Bool) {
        self.phase = phase
        if phase != .idle && isEditingText {
            exitTextEditing(animated: false)
        }
        setStatus(status)
        let contentChanged = text != lastRenderedText || preview != lastRenderedPreview
        if contentChanged {
            lastRenderedText = text
            lastRenderedPreview = preview
            let bodyFont = UIFont.preferredFont(forTextStyle: .title3)
            if preview.isEmpty {
                editor.textColor = .label
                editor.font = bodyFont
                editor.text = text
            } else {
                let attributed = NSMutableAttributedString(
                    string: text,
                    attributes: [.font: bodyFont, .foregroundColor: UIColor.label]
                )
                let previewColor: UIColor = preview.kind == .streaming ? .secondaryLabel : .tertiaryLabel
                attributed.append(NSAttributedString(
                    string: preview.text,
                    attributes: [.font: bodyFont, .foregroundColor: previewColor]
                ))
                editor.attributedText = attributed
            }
            if !isEditingText && (!text.isEmpty || !preview.isEmpty) {
                scrollEditorToBottom()
            }
        }
        if !editing {
            editor.isEditable = false
        }
        wave.phase = phase
        wave.caption.text = caption
        wave.accessibilityLabel = caption
        if phase != .listening { wave.level = 0 }
        memoryButton.isHidden = !settingsEnabled
        settingsButton.isHidden = !settingsEnabled
        syncPresentation(animated: false)
    }

    func setStatus(_ status: String) {
        let isStreaming = status.hasPrefix("听到 · ")
            || status.hasPrefix("整理 · ")
            || status.hasPrefix("助手 · ")
        if isStreaming {
            guide.numberOfLines = 1
            guide.lineBreakMode = .byTruncatingHead
        } else {
            guide.numberOfLines = 2
            guide.lineBreakMode = .byTruncatingTail
        }
        guide.text = status
    }

    private func syncPresentation(animated: Bool) {
        let hasContent = !lastRenderedText.isEmpty || !lastRenderedPreview.isEmpty || isEditingText
        let showCard = hasContent
        let showActionBar = showCard && !isEditingText && !lastRenderedText.isEmpty && phase == .idle
        let hideWave = isEditingText
        let showHeaderTools = phase == .idle && !isEditingText

        let applyChanges = {
            self.emptyHero.isHidden = showCard
            self.previewCard.isHidden = !showCard
            self.cardDivider.isHidden = !showActionBar
            self.cardActionBar.isHidden = !showActionBar
            self.wave.isHidden = hideWave
            self.memoryButton.isHidden = !showHeaderTools
            self.settingsButton.isHidden = !showHeaderTools
            self.doneEditingButton.isHidden = !self.isEditingText
            self.view.layoutIfNeeded()
        }
        if animated {
            UIView.animate(withDuration: 0.22, delay: 0, options: [.curveEaseInOut]) {
                applyChanges()
            }
        } else {
            applyChanges()
        }
    }

    /// Enters tap-word text editing mode at the tapped character (or end of text)
    /// and hides the bottom VoiceWave so the native system keyboard replaces it.
    func beginTextEditing(at point: CGPoint? = nil) {
        guard phase == .idle, !lastRenderedText.isEmpty, !isEditingText else { return }
        isEditingText = true
        editor.isEditable = true
        syncPresentation(animated: true)
        editor.becomeFirstResponder()
        if let point, let position = editor.closestPosition(to: point) {
            editor.selectedTextRange = editor.textRange(from: position, to: position)
        } else {
            let end = editor.endOfDocument
            editor.selectedTextRange = editor.textRange(from: end, to: end)
        }
        setStatus("微调模式 · 点击「完成」收起键盘返回语音")
    }

    private func exitTextEditing(animated: Bool) {
        isEditingText = false
        editor.isEditable = false
        if editor.isFirstResponder {
            editor.resignFirstResponder()
        }
        lastRenderedText = editor.text ?? ""
        lastRenderedPreview = LivePreview()
        let caption = lastRenderedText.isEmpty ? "轻点波形开始" : "轻点波形继续"
        wave.caption.text = caption
        wave.accessibilityLabel = caption
        if lastRenderedText.isEmpty {
            setStatus("轻点下方波形开始口述，说完后轻点正文任意词可微调。")
        } else {
            setStatus("轻点正文任意词微调，或轻点下方波形继续口述。")
        }
        syncPresentation(animated: animated)
    }

    @objc private func handlePreviewTap(_ gesture: UITapGestureRecognizer) {
        guard gesture.state == .ended, phase == .idle, !isEditingText, !lastRenderedText.isEmpty else {
            return
        }
        let point = gesture.location(in: editor)
        beginTextEditing(at: point)
    }

    @objc private func clearTapped() {
        guard phase == .idle else { return }
        lastRenderedText = ""
        lastRenderedPreview = LivePreview()
        editor.text = ""
        onClear?()
        wave.caption.text = "轻点波形开始"
        wave.accessibilityLabel = "轻点波形开始"
        setStatus("已清空，轻点下方波形开始口述。")
        syncPresentation(animated: true)
    }

    private func scrollEditorToBottom() {
        let length = (editor.text as NSString).length
        guard length > 0 else { return }
        editor.layoutIfNeeded()
        editor.scrollRangeToVisible(NSRange(location: length - 1, length: 1))
    }

    private static func fixedGuideHeight(for font: UIFont) -> CGFloat {
        ceil(font.lineHeight * 2) + 2
    }

    func setLevel(_ level: CGFloat) {
        wave.level = level
    }

    @objc private func dismissKeyboard() {
        guard isEditingText || editor.isFirstResponder else { return }
        exitTextEditing(animated: true)
    }

    private func makeKeyboardToolbar() -> UIToolbar {
        let toolbar = UIToolbar(frame: CGRect(x: 0, y: 0, width: 320, height: 44))
        toolbar.sizeToFit()
        let spacer = UIBarButtonItem(barButtonSystemItem: .flexibleSpace, target: nil, action: nil)
        let done = UIBarButtonItem(title: "完成", style: .done, target: self, action: #selector(dismissKeyboard))
        done.accessibilityIdentifier = "dismiss-keyboard"
        toolbar.items = [spacer, done]
        return toolbar
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer) -> Bool {
        gestureRecognizer.view === editor
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        if gestureRecognizer.view === editor {
            return phase == .idle && !isEditingText && !lastRenderedText.isEmpty
        }
        guard editor.isFirstResponder else { return false }
        if let touched = touch.view {
            if touched === editor || touched.isDescendant(of: editor) { return false }
            if touched is UIControl || touched.isDescendant(of: wave) { return false }
        }
        return true
    }

    func textViewDidChange(_ textView: UITextView) {
        lastRenderedText = textView.text ?? ""
        lastRenderedPreview = LivePreview()
    }

    func textViewDidEndEditing(_ textView: UITextView) {
        if isEditingText {
            exitTextEditing(animated: true)
        }
    }

    private func avoidReservedRegions() {
#if !WOOC_SDK_BELOW_27_1
        guard #available(iOS 27.1, *) else { return }
        let divisions = view.reservedRegions(kind: .division).filter(\.isActive)
        let occlusions = view.reservedRegions(kind: .occlusion).filter(\.isActive)
        var inset = UIEdgeInsets.zero
        for region in divisions + occlusions {
            let frame = region.frame.inset(by: UIEdgeInsets(
                top: -region.margins.top, left: -region.margins.left,
                bottom: -region.margins.bottom, right: -region.margins.right))
            if frame.width >= frame.height {
                if frame.midY < view.bounds.midY {
                    inset.top = max(inset.top, frame.maxY - view.safeAreaInsets.top)
                } else {
                    inset.bottom = max(inset.bottom, view.bounds.maxY - frame.minY - view.safeAreaInsets.bottom)
                }
            } else if frame.midX < view.bounds.midX {
                inset.left = max(inset.left, frame.maxX - view.safeAreaInsets.left)
            } else {
                inset.right = max(inset.right, view.bounds.maxX - frame.minX - view.safeAreaInsets.right)
            }
        }
        additionalSafeAreaInsets = inset
#endif
    }
}
