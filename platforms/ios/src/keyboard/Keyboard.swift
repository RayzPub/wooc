import UIKit

#if !(DEBUG && WOOC_DEMO)
// Live capture currently runs in the containing app. Don't simulate dictation
// or disable the system dictation key in the standard keyboard.
final class Keyboard: UIInputViewController {
    override func viewDidLoad() {
        super.viewDidLoad()
        let title = UILabel()
        title.text = "wooc"
        title.font = .systemFont(ofSize: 18, weight: .bold)
        let globe = UIButton(type: .system)
        globe.setImage(UIImage(systemName: "globe"), for: .normal)
        globe.accessibilityLabel = "切换键盘"
        globe.addTarget(self, action: #selector(handleInputModeList(from:with:)), for: .allTouchEvents)
        globe.isHidden = !needsInputModeSwitchKey
        let header = UIStackView(arrangedSubviews: [title, globe])
        let voice = VoiceWave()
        voice.isEnabled = false
        voice.caption.text = "请在 wooc 主应用中使用 Live 听写"
        voice.accessibilityLabel = voice.caption.text
        voice.accessibilityTraits = .staticText
        let panel = UIStackView(arrangedSubviews: [header, voice])
        panel.axis = .vertical
        panel.spacing = 6
        panel.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(panel)
        let height = view.heightAnchor.constraint(equalToConstant: 198)
        height.priority = .defaultHigh
        keyboardHeight = height
        let leading = panel.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 10)
        let trailing = panel.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -10)
        panelLeading = leading
        panelTrailing = trailing
        NSLayoutConstraint.activate([
            height,
            header.heightAnchor.constraint(equalToConstant: 44),
            globe.widthAnchor.constraint(equalToConstant: 44),
            leading,
            trailing,
            panel.topAnchor.constraint(equalTo: view.topAnchor, constant: 2),
            panel.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -6)
        ])
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        adaptToAvailableSpace()
    }

    private var keyboardHeight: NSLayoutConstraint?
    private var panelLeading: NSLayoutConstraint?
    private var panelTrailing: NSLayoutConstraint?

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        adaptToAvailableSpace()
    }

    private func adaptToAvailableSpace() {
        let compact = traitCollection.verticalSizeClass == .compact
        let wide = view.bounds.width >= 700
        keyboardHeight?.constant = compact ? 156 : (wide ? 228 : 198)
        var leading: CGFloat = 10
        var trailing: CGFloat = 10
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
