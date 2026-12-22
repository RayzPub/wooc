import UIKit

/// Hosts the draft and Live controls. On iOS 27.1 the two panes follow
/// the available size: regular-width landscape puts the preview on the leading
/// side and the draft on the trailing side, regular-width portrait stacks the
/// preview above the draft, and compact width keeps the draft alone.
/// Earlier systems keep a stack.
final class WorkspaceController: UIViewController {
    let draft = DraftPaneController()
    let companion = CompanionPaneController()
    private let fallback = UIStackView()
    private var arrangement: UIViewController?
    private var paneLayout: PaneLayout?
    private var appliedSize: CGSize = .zero
    private var compactPins: [NSLayoutConstraint] = []
    private var arrangedPins: [NSLayoutConstraint] = []

    private enum PaneLayout: Equatable {
        case compactInput
        case stacked
        case sideBySide
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemGroupedBackground
        if #available(iOS 27.1, *) {
            installArrangement()
        } else {
            installFallback()
        }
        draft.onDraftChange = { [weak self] in self?.refreshCompanion() }
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        paneLayout = nil
        view.setNeedsLayout()
    }

    override func viewWillTransition(to size: CGSize, with coordinator: UIViewControllerTransitionCoordinator) {
        super.viewWillTransition(to: size, with: coordinator)
        paneLayout = nil
        coordinator.animate(alongsideTransition: { _ in
            self.view.setNeedsLayout()
        }, completion: { _ in
            self.paneLayout = nil
            self.view.setNeedsLayout()
            self.view.layoutIfNeeded()
        })
    }

    override func viewSafeAreaInsetsDidChange() {
        super.viewSafeAreaInsetsDidChange()
        paneLayout = nil
        view.setNeedsLayout()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        if #available(iOS 27.1, *) {
            updatePaneLayout()
        }
        refreshCompanion()
        draft.setCopyVisible(!(draft.editor.text ?? "").isEmpty)
    }

    func apply(draft text: String, status: String, editing: Bool, liveTitle: String, settingsEnabled: Bool) {
        draft.apply(draft: text, status: status, editing: editing, liveTitle: liveTitle, settingsEnabled: settingsEnabled)
        companion.apply(status: status, draft: text)
        refreshCompanion()
    }

    private func refreshCompanion() {
        if #available(iOS 27.1, *), arrangement != nil {
            let companionVisible = companion.view.window != nil
                && companion.view.bounds.width > 40
                && companion.view.bounds.height > 40
            draft.setGuideHidden(companionVisible)
            companion.apply(status: draft.guide.text ?? "", draft: draft.editor.text ?? "")
        } else {
            draft.setGuideHidden(false)
        }
    }

    @available(iOS 27.1, *)
    private func installArrangement() {
        let arrangement = UIArrangementViewController()
        addChild(arrangement)
        arrangement.view.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(arrangement.view)
        NSLayoutConstraint.activate([
            arrangement.view.topAnchor.constraint(equalTo: view.topAnchor),
            arrangement.view.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            arrangement.view.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            arrangement.view.bottomAnchor.constraint(equalTo: view.bottomAnchor)
        ])
        arrangement.didMove(toParent: self)
        self.arrangement = arrangement
        updatePaneLayout()
    }

    @available(iOS 27.1, *)
    private func updatePaneLayout() {
        guard let arrangement = arrangement as? UIArrangementViewController else { return }
        let size = view.bounds.size
        guard size.width > 1, size.height > 1 else { return }
        let next: PaneLayout
        if traitCollection.horizontalSizeClass != .regular {
            next = .compactInput
        } else if size.width > size.height {
            next = .sideBySide
        } else {
            next = .stacked
        }
        guard next != paneLayout || size != appliedSize else {
            if next != .compactInput { pinArrangedPanes() }
            return
        }
        paneLayout = next
        appliedSize = size
        if next != .compactInput {
            hideCompactDraft()
            clearArrangedPins()
        }
        var split = UISplitArrangement.split
        switch next {
        case .sideBySide:
            arrangement.setViewController(companion, for: .primary)
            arrangement.setViewController(draft, for: .secondary)
            var preview = split.defaultViewProperties
            preview.width.minimum = .absolute(220)
            preview.width.preferred = .fractional(0.38)
            preview.height.preferred = .fractional(1)
            split.setViewProperties(preview, for: .primary)
            var input = split.defaultViewProperties
            input.width.preferred = .fractional(0.62)
            input.height.preferred = .fractional(1)
            input.layoutPriority = 1
            split.setViewProperties(input, for: .secondary)
            split = split.axes(.horizontal)
            companion.setStacked(false)
        case .stacked:
            arrangement.setViewController(companion, for: .primary)
            arrangement.setViewController(draft, for: .secondary)
            var preview = split.defaultViewProperties
            preview.width.preferred = .fractional(1)
            preview.height.preferred = .fractional(0.38)
            split.setViewProperties(preview, for: .primary)
            var input = split.defaultViewProperties
            input.width.preferred = .fractional(1)
            input.height.preferred = .fractional(0.62)
            input.layoutPriority = 1
            split.setViewProperties(input, for: .secondary)
            split = split.axes(.vertical)
            companion.setStacked(true)
        case .compactInput:
            arrangement.setViewController(nil, for: .primary)
            arrangement.setViewController(nil, for: .secondary)
            companion.setStacked(false)
        }
        arrangement.updateArrangement(split)
        if next == .compactInput {
            arrangement.view.isHidden = true
            clearArrangedPins()
            showCompactDraft()
        } else {
            arrangement.view.isHidden = false
            pinArrangedPanes()
        }
    }

    private func pinArrangedPanes() {
        if arrangedPins.count == 8, arrangedPins.allSatisfy(\.isActive) { return }
        clearArrangedPins()
        for pane in [companion, draft] as [UIViewController] {
            guard let host = pane.view.superview else { continue }
            pane.view.translatesAutoresizingMaskIntoConstraints = false
            arrangedPins += [
                pane.view.topAnchor.constraint(equalTo: host.topAnchor),
                pane.view.leadingAnchor.constraint(equalTo: host.leadingAnchor),
                pane.view.trailingAnchor.constraint(equalTo: host.trailingAnchor),
                pane.view.bottomAnchor.constraint(equalTo: host.bottomAnchor)
            ]
        }
        NSLayoutConstraint.activate(arrangedPins)
    }

    private func clearArrangedPins() {
        NSLayoutConstraint.deactivate(arrangedPins)
        arrangedPins = []
    }

    private func showCompactDraft() {
        clearArrangedPins()
        guard draft.parent !== self else { return }
        addChild(draft)
        draft.view.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(draft.view)
        let margins = view.layoutMarginsGuide
        compactPins = [
            draft.view.topAnchor.constraint(equalTo: margins.topAnchor),
            draft.view.leadingAnchor.constraint(equalTo: margins.leadingAnchor),
            draft.view.trailingAnchor.constraint(equalTo: margins.trailingAnchor),
            draft.view.bottomAnchor.constraint(equalTo: view.keyboardLayoutGuide.topAnchor)
        ]
        NSLayoutConstraint.activate(compactPins)
        draft.didMove(toParent: self)
    }

    private func hideCompactDraft() {
        guard draft.parent === self else { return }
        NSLayoutConstraint.deactivate(compactPins)
        compactPins = []
        draft.willMove(toParent: nil)
        draft.view.removeFromSuperview()
        draft.removeFromParent()
    }

    private func installFallback() {
        addChild(draft)
        draft.view.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(draft.view)
        let margins = view.layoutMarginsGuide
        NSLayoutConstraint.activate([
            draft.view.topAnchor.constraint(equalTo: margins.topAnchor),
            draft.view.leadingAnchor.constraint(equalTo: margins.leadingAnchor),
            draft.view.trailingAnchor.constraint(equalTo: margins.trailingAnchor),
            draft.view.bottomAnchor.constraint(equalTo: view.keyboardLayoutGuide.topAnchor)
        ])
        draft.didMove(toParent: self)
        fallback.isHidden = true
    }
}

final class DraftPaneController: UIViewController, UITextViewDelegate {
    let editor = UITextView()
    let guide = UILabel()
    let liveButton = UIButton(configuration: .filled())
    let copyButton = UIButton(configuration: .tinted())
    let settingsButton = UIButton(configuration: .plain())
    var onDraftChange: (() -> Void)?
    private let titleLabel = UILabel()
    private var stackBottom: NSLayoutConstraint?
    private var foldPad: NSLayoutConstraint?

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
        editor.setContentHuggingPriority(.defaultLow, for: .vertical)
        editor.setContentCompressionResistancePriority(.defaultLow, for: .vertical)
        editor.heightAnchor.constraint(greaterThanOrEqualToConstant: 120).isActive = true
        let header = UIStackView(arrangedSubviews: [titleLabel, UIView(), settingsButton])
        header.alignment = .center
        guide.numberOfLines = 0
        guide.font = .preferredFont(forTextStyle: .subheadline)
        guide.adjustsFontForContentSizeCategory = true
        guide.textColor = .secondaryLabel
        guide.text = "开启 Live 后可以听写、改口或提问。结束后可复制正文。"
        liveButton.setTitle("开始 Live", for: .normal)
        copyButton.setTitle("复制", for: .normal)
        copyButton.isHidden = true
        let actions = UIStackView(arrangedSubviews: [liveButton, copyButton])
        actions.spacing = 8
        liveButton.setContentHuggingPriority(.defaultLow, for: .horizontal)
        copyButton.setContentHuggingPriority(.required, for: .horizontal)
        actions.heightAnchor.constraint(greaterThanOrEqualToConstant: 46).isActive = true
        editor.font = .preferredFont(forTextStyle: .title3)
        editor.adjustsFontForContentSizeCategory = true
        editor.layer.cornerRadius = 14
        editor.accessibilityIdentifier = "draft"
        editor.backgroundColor = .secondarySystemGroupedBackground
        editor.delegate = self
        let stack = UIStackView(arrangedSubviews: [header, guide, editor, actions])
        stack.axis = .vertical
        stack.spacing = 16
        stack.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(stack)
        let margins = view.layoutMarginsGuide
        let bottom = stack.bottomAnchor.constraint(equalTo: view.keyboardLayoutGuide.topAnchor, constant: -12)
        let fold = stack.centerXAnchor.constraint(equalTo: view.centerXAnchor)
        fold.priority = .defaultLow
        stackBottom = bottom
        foldPad = fold
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: margins.topAnchor, constant: 12),
            stack.leadingAnchor.constraint(equalTo: margins.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: margins.trailingAnchor),
            bottom,
            fold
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

    func apply(draft text: String, status: String, editing: Bool, liveTitle: String, settingsEnabled: Bool) {
        guide.text = status
        editor.isEditable = editing
        editor.text = text
        liveButton.setTitle(liveTitle, for: .normal)
        settingsButton.isHidden = !settingsEnabled
        setCopyVisible(!text.isEmpty)
    }

    func setGuideHidden(_ hidden: Bool) {
        guide.isHidden = hidden
    }

    func setCopyVisible(_ visible: Bool) {
        copyButton.isHidden = !visible
    }

    func textViewDidChange(_ textView: UITextView) {
        setCopyVisible(!(textView.text ?? "").isEmpty)
        onDraftChange?()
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

final class CompanionPaneController: UIViewController {
    private let heading = UILabel()
    private let status = UILabel()
    private let preview = UILabel()
    private let hint = UILabel()

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .secondarySystemGroupedBackground
        heading.text = "本轮"
        heading.font = .preferredFont(forTextStyle: .title2)
        heading.adjustsFontForContentSizeCategory = true
        status.font = .preferredFont(forTextStyle: .title3)
        status.adjustsFontForContentSizeCategory = true
        status.numberOfLines = 0
        status.text = "开启 Live 后可以听写、改口或提问。结束后可复制正文。"
        preview.font = .preferredFont(forTextStyle: .body)
        preview.adjustsFontForContentSizeCategory = true
        preview.numberOfLines = 0
        preview.textColor = .secondaryLabel
        preview.text = "右侧输入后，草稿会显示在这里。"
        hint.font = .preferredFont(forTextStyle: .footnote)
        hint.adjustsFontForContentSizeCategory = true
        hint.numberOfLines = 0
        hint.textColor = .tertiaryLabel
        hint.text = "展开 iPhone Duo 后，左侧预览本轮内容，右侧输入和修改。内屏竖过来时，预览在上，输入在下。"
        let stack = UIStackView(arrangedSubviews: [heading, status, preview, hint, UIView()])
        stack.axis = .vertical
        stack.spacing = 14
        stack.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(stack)
        let margins = view.layoutMarginsGuide
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: margins.topAnchor, constant: 20),
            stack.leadingAnchor.constraint(equalTo: margins.leadingAnchor, constant: 8),
            stack.trailingAnchor.constraint(equalTo: margins.trailingAnchor, constant: -8),
            stack.bottomAnchor.constraint(equalTo: view.keyboardLayoutGuide.topAnchor, constant: -16)
        ])
    }

    func apply(status text: String, draft: String) {
        status.text = text
        preview.text = draft.isEmpty ? emptyPreview : draft
    }

    func setStacked(_ stacked: Bool) {
        emptyPreview = stacked ? "下方输入后，草稿会显示在这里。" : "右侧输入后，草稿会显示在这里。"
        if preview.text == "右侧输入后，草稿会显示在这里。" || preview.text == "下方输入后，草稿会显示在这里。" {
            preview.text = emptyPreview
        }
    }

    private var emptyPreview = "右侧输入后，草稿会显示在这里。"
}
