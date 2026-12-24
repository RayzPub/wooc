import UIKit

/// Hosts the draft and the waveform control. The same single pane is used on
/// compact iPhone, Duo inner portrait, and Duo inner landscape.
final class WorkspaceController: UIViewController {
    let draft = DraftPaneController()

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemGroupedBackground
        addChild(draft)
        draft.view.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(draft.view)
        let margins = view.layoutMarginsGuide
        let width = draft.view.widthAnchor.constraint(lessThanOrEqualToConstant: 720)
        width.priority = .defaultHigh
        NSLayoutConstraint.activate([
            draft.view.topAnchor.constraint(equalTo: margins.topAnchor),
            draft.view.bottomAnchor.constraint(equalTo: view.keyboardLayoutGuide.topAnchor),
            draft.view.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            draft.view.leadingAnchor.constraint(greaterThanOrEqualTo: margins.leadingAnchor),
            draft.view.trailingAnchor.constraint(lessThanOrEqualTo: margins.trailingAnchor),
            draft.view.widthAnchor.constraint(equalTo: margins.widthAnchor).withPriority(.defaultLow),
            width
        ])
        draft.didMove(toParent: self)
    }

    func apply(draft text: String, preview: LivePreview = LivePreview(), status: String, editing: Bool,
               phase: VoiceWave.Phase, caption: String, settingsEnabled: Bool) {
        draft.apply(draft: text, preview: preview, status: status, editing: editing, phase: phase,
                    caption: caption, settingsEnabled: settingsEnabled)
    }
}

private extension NSLayoutConstraint {
    func withPriority(_ priority: UILayoutPriority) -> NSLayoutConstraint {
        self.priority = priority
        return self
    }
}

final class DraftPaneController: UIViewController, UITextViewDelegate, UIGestureRecognizerDelegate {
    let editor = UITextView()
    let guide = UILabel()
    let wave = VoiceWave()
    let copyButton = UIButton(configuration: .tinted())
    let memoryButton = UIButton(configuration: .plain())
    let settingsButton = UIButton(configuration: .plain())
    private let titleLabel = UILabel()
    private var guideHeight: NSLayoutConstraint?
    private var lastRenderedText = ""
    private var lastRenderedPreview = LivePreview()
    private var phase = VoiceWave.Phase.idle

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemGroupedBackground
        titleLabel.text = "wooc"
        titleLabel.font = .preferredFont(forTextStyle: .largeTitle)
        titleLabel.adjustsFontForContentSizeCategory = true
        var memoryCfg = UIButton.Configuration.plain()
        memoryCfg.title = "词库"
        memoryCfg.contentInsets = NSDirectionalEdgeInsets(top: 8, leading: 4, bottom: 8, trailing: 4)
        memoryButton.configuration = memoryCfg
        memoryButton.accessibilityLabel = "词库与常用信息"
        memoryButton.accessibilityIdentifier = "open-memory"
        memoryButton.setContentHuggingPriority(.required, for: .horizontal)
        memoryButton.setContentCompressionResistancePriority(.required, for: .horizontal)

        var settings = UIButton.Configuration.plain()
        settings.title = "设置"
        settings.contentInsets = NSDirectionalEdgeInsets(top: 8, leading: 4, bottom: 8, trailing: 0)
        settingsButton.configuration = settings
        settingsButton.accessibilityLabel = "设置"
        settingsButton.setContentHuggingPriority(.required, for: .horizontal)
        settingsButton.setContentCompressionResistancePriority(.required, for: .horizontal)
        NSLayoutConstraint.activate([
            memoryButton.widthAnchor.constraint(greaterThanOrEqualToConstant: 44),
            memoryButton.heightAnchor.constraint(greaterThanOrEqualToConstant: 44),
            settingsButton.widthAnchor.constraint(greaterThanOrEqualToConstant: 44),
            settingsButton.heightAnchor.constraint(greaterThanOrEqualToConstant: 44)
        ])
        copyButton.setTitle("复制", for: .normal)
        copyButton.isHidden = true
        copyButton.setContentHuggingPriority(.required, for: .horizontal)
        let header = UIStackView(arrangedSubviews: [titleLabel, UIView(), copyButton, memoryButton, settingsButton])
        header.alignment = .center
        header.spacing = 8
        guide.numberOfLines = 2
        guide.lineBreakMode = .byTruncatingTail
        guide.font = .preferredFont(forTextStyle: .subheadline)
        guide.adjustsFontForContentSizeCategory = true
        guide.textColor = .secondaryLabel
        guide.text = "轻点波形开始听写。结束后可复制正文。"
        let fixedGuideHeight = guide.heightAnchor.constraint(
            equalToConstant: Self.fixedGuideHeight(for: guide.font)
        )
        guideHeight = fixedGuideHeight
        fixedGuideHeight.isActive = true
        editor.setContentHuggingPriority(.defaultLow, for: .vertical)
        editor.setContentCompressionResistancePriority(.defaultLow, for: .vertical)
        editor.heightAnchor.constraint(greaterThanOrEqualToConstant: 120).isActive = true
        editor.font = .preferredFont(forTextStyle: .title3)
        editor.adjustsFontForContentSizeCategory = true
        editor.textContainerInset = UIEdgeInsets(top: 10, left: 10, bottom: 10, right: 10)
        editor.layer.cornerRadius = 14
        editor.accessibilityIdentifier = "draft"
        editor.backgroundColor = .secondarySystemGroupedBackground
        editor.keyboardDismissMode = .interactive
        editor.inputAccessoryView = makeKeyboardToolbar()
        editor.delegate = self

        let tapOutside = UITapGestureRecognizer(target: self, action: #selector(dismissKeyboard))
        tapOutside.cancelsTouchesInView = false
        tapOutside.delegate = self
        view.addGestureRecognizer(tapOutside)
        wave.accessibilityIdentifier = "live-wave"
        wave.caption.text = "轻点波形开始"
        wave.accessibilityLabel = wave.caption.text
        wave.heightAnchor.constraint(equalToConstant: 128).isActive = true
        let stack = UIStackView(arrangedSubviews: [header, guide, editor, wave])
        stack.axis = .vertical
        stack.spacing = 16
        stack.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(stack)
        let margins = view.layoutMarginsGuide
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: margins.topAnchor, constant: 12),
            stack.leadingAnchor.constraint(equalTo: margins.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: margins.trailingAnchor),
            stack.bottomAnchor.constraint(equalTo: view.keyboardLayoutGuide.topAnchor, constant: -12)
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
        setStatus(status)
        editor.isEditable = editing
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
            if !editing && (!text.isEmpty || !preview.isEmpty) {
                scrollEditorToBottom()
            }
        }
        wave.phase = phase
        wave.caption.text = caption
        wave.accessibilityLabel = caption
        if phase != .listening { wave.level = 0 }
        memoryButton.isHidden = !settingsEnabled
        settingsButton.isHidden = !settingsEnabled
        setCopyVisible(!text.isEmpty)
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

    func setCopyVisible(_ visible: Bool) {
        copyButton.isHidden = !visible
    }

    @objc private func dismissKeyboard() {
        editor.resignFirstResponder()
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

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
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
        let empty = lastRenderedText.isEmpty
        setCopyVisible(!empty)
        guard phase == .idle else { return }
        let caption = empty ? "轻点波形开始" : "轻点波形继续"
        wave.caption.text = caption
        wave.accessibilityLabel = caption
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
