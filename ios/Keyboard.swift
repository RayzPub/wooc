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
        NSLayoutConstraint.activate([
            height,
            header.heightAnchor.constraint(equalToConstant: 44),
            globe.widthAnchor.constraint(equalToConstant: 44),
            panel.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 10),
            panel.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -10),
            panel.topAnchor.constraint(equalTo: view.topAnchor, constant: 2),
            panel.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -6)
        ])
    }
}
#endif
