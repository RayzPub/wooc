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

    func apply(draft text: String, status: String, editing: Bool, phase: VoiceWave.Phase,
               caption: String, settingsEnabled: Bool) {
        draft.apply(draft: text, status: status, editing: editing, phase: phase,
                    caption: caption, settingsEnabled: settingsEnabled)
    }
}

private extension NSLayoutConstraint {
    func withPriority(_ priority: UILayoutPriority) -> NSLayoutConstraint {
        self.priority = priority
        return self
    }
}

final class DraftPaneController: UIViewController, UITextViewDelegate {
    let editor = UITextView()
    let guide = UILabel()
    let wave = VoiceWave()
    let copyButton = UIButton(configuration: .tinted())
    let settingsButton = UIButton(configuration: .plain())
    private let titleLabel = UILabel()
    private var phase = VoiceWave.Phase.idle

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemGroupedBackground
        titleLabel.text = "wooc"
        titleLabel.font = .preferredFont(forTextStyle: .largeTitle)
        titleLabel.adjustsFontForContentSizeCategory = true
        var settings = UIButton.Configuration.plain()
        settings.title = "密钥"
        settings.contentInsets = NSDirectionalEdgeInsets(top: 8, leading: 4, bottom: 8, trailing: 0)
        settingsButton.configuration = settings
        settingsButton.accessibilityLabel = "密钥"
        settingsButton.setContentHuggingPriority(.required, for: .horizontal)
        settingsButton.setContentCompressionResistancePriority(.required, for: .horizontal)
        NSLayoutConstraint.activate([
            settingsButton.widthAnchor.constraint(greaterThanOrEqualToConstant: 44),
            settingsButton.heightAnchor.constraint(greaterThanOrEqualToConstant: 44)
        ])
        copyButton.setTitle("复制", for: .normal)
        copyButton.isHidden = true
        copyButton.setContentHuggingPriority(.required, for: .horizontal)
        let header = UIStackView(arrangedSubviews: [titleLabel, UIView(), copyButton, settingsButton])
        header.alignment = .center
        header.spacing = 8
        guide.numberOfLines = 0
        guide.font = .preferredFont(forTextStyle: .subheadline)
        guide.adjustsFontForContentSizeCategory = true
        guide.textColor = .secondaryLabel
        guide.text = "轻点波形开始听写。结束后可复制正文。"
        editor.setContentHuggingPriority(.defaultLow, for: .vertical)
        editor.setContentCompressionResistancePriority(.defaultLow, for: .vertical)
        editor.heightAnchor.constraint(greaterThanOrEqualToConstant: 120).isActive = true
        editor.font = .preferredFont(forTextStyle: .title3)
        editor.adjustsFontForContentSizeCategory = true
        editor.layer.cornerRadius = 14
        editor.accessibilityIdentifier = "draft"
        editor.backgroundColor = .secondarySystemGroupedBackground
        editor.delegate = self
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
        view.setNeedsLayout()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        avoidReservedRegions()
    }

    func apply(draft text: String, status: String, editing: Bool, phase: VoiceWave.Phase,
               caption: String, settingsEnabled: Bool) {
        self.phase = phase
        guide.text = status
        editor.isEditable = editing
        editor.text = text
        wave.phase = phase
        wave.caption.text = caption
        wave.accessibilityLabel = caption
        if phase != .listening { wave.level = 0 }
        settingsButton.isHidden = !settingsEnabled
        setCopyVisible(!text.isEmpty)
    }

    func setLevel(_ level: CGFloat) {
        wave.level = level
    }

    func setCopyVisible(_ visible: Bool) {
        copyButton.isHidden = !visible
    }

    func textViewDidChange(_ textView: UITextView) {
        let empty = (textView.text ?? "").isEmpty
        setCopyVisible(!empty)
        guard phase == .idle else { return }
        let caption = empty ? "轻点波形开始" : "轻点波形继续"
        wave.caption.text = caption
        wave.accessibilityLabel = caption
    }

    private func avoidReservedRegions() {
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
    }
}
