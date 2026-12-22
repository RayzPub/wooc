#if DEBUG && WOOC_DEMO
import UIKit
import WebKit

final class Keyboard: UIInputViewController {
    private var draft = Draft()
    private let preview = UILabel()

    private let panel = UIStackView()
    private var keyboardHeight: NSLayoutConstraint?
    private var panelLeading: NSLayoutConstraint?
    private var panelTrailing: NSLayoutConstraint?
    private let voice = VoiceWave()
    private let tools = UIStackView()
    private let review = UIStackView()
    private let mode = UIButton(type: .system)
    private let writeButton = UIButton(type: .system)
    private let undoButton = UIButton(type: .system)
    private var debugging = false
    private let accent = UIColor { $0.userInterfaceStyle == .dark
        ? UIColor(red: 0.34, green: 0.48, blue: 1, alpha: 1)
        : UIColor(red: 0.20, green: 0.32, blue: 0.87, alpha: 1) }
    private let surface = UIColor { $0.userInterfaceStyle == .dark
        ? UIColor(white: 0.29, alpha: 1) : .white }
    override func viewDidLoad() {
        super.viewDidLoad()
        hasDictationKey = true
        let brand = UILabel()
        brand.text = "wooc"
        brand.font = .systemFont(ofSize: 18, weight: .bold)
        let mark = UIImageView(image: UIImage(systemName: "waveform"))
        mark.tintColor = accent
        mark.contentMode = .scaleAspectFit
        mark.widthAnchor.constraint(equalToConstant: 21).isActive = true
        badge.font = .systemFont(ofSize: 12, weight: .medium)
        badge.textColor = .secondaryLabel
        let header = UIStackView(arrangedSubviews: [mark, brand, badge, UIView()])
        badge.setContentHuggingPriority(.required, for: .horizontal)
        header.spacing = 5
        header.alignment = .center
        header.isLayoutMarginsRelativeArrangement = true
        header.directionalLayoutMargins = .init(top: 0, leading: 6, bottom: 0, trailing: 2)
        brand.setContentHuggingPriority(.required, for: .horizontal)
        brand.setContentCompressionResistancePriority(.required, for: .horizontal)
        if needsInputModeSwitchKey {
            let globe = UIButton(type: .system)
            globe.setImage(UIImage(systemName: "globe"), for: .normal)
            globe.tintColor = .label
            globe.accessibilityLabel = "切换键盘"
            globe.addTarget(self, action: #selector(handleInputModeList(from:with:)), for: .allTouchEvents)
            header.addArrangedSubview(globe)
            globe.widthAnchor.constraint(equalToConstant: 44).isActive = true
        }
        mode.addTarget(self, action: #selector(toggleDebug), for: .touchUpInside)
        header.addArrangedSubview(mode)
        mode.widthAnchor.constraint(equalToConstant: 74).isActive = true
        let samples = UIStackView()
        let audio = UIStackView()
        for row in [samples, audio] {
            row.distribution = .fillEqually
            row.spacing = 8
            tools.addArrangedSubview(row)
        }
        samples.addArrangedSubview(tool("示例", "doc.text", #selector(sample)))
        samples.addArrangedSubview(tool("改写", "wand.and.stars", #selector(revise)))
        let mic = tool("麦克风 · 5 秒", "mic", #selector(testMic))
        mic.accessibilityLabel = "测试麦克风（5 秒）"
        audio.addArrangedSubview(mic)
        tools.axis = .vertical
        tools.spacing = 8
        tools.distribution = .fillEqually
        preview.numberOfLines = 2
        preview.font = .systemFont(ofSize: 15, weight: .medium)
        preview.adjustsFontSizeToFitWidth = true
        preview.minimumScaleFactor = 0.8
        preview.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        undoButton.setImage(UIImage(systemName: "arrow.uturn.backward"), for: .normal)
        undoButton.accessibilityLabel = "撤销"
        undoButton.tintColor = .label
        undoButton.addTarget(self, action: #selector(undo), for: .touchUpInside)
        undoButton.widthAnchor.constraint(equalToConstant: 40).isActive = true
        writeButton.configuration = .filled()
        writeButton.tintColor = accent
        writeButton.setTitle("写入", for: .normal)
        writeButton.addTarget(self, action: #selector(commit), for: .touchUpInside)
        writeButton.widthAnchor.constraint(equalToConstant: 68).isActive = true
        review.addArrangedSubview(preview)
        review.addArrangedSubview(undoButton)
        review.addArrangedSubview(writeButton)
        review.alignment = .center
        review.backgroundColor = surface
        review.layer.cornerRadius = 13
        review.isLayoutMarginsRelativeArrangement = true
        review.directionalLayoutMargins = .init(top: 4, leading: 12, bottom: 4, trailing: 6)
        voice.addTarget(self, action: #selector(waveTapped), for: .touchUpInside)

        panel.axis = .vertical
        panel.spacing = 6
        panel.translatesAutoresizingMaskIntoConstraints = false
        for item in [header, review, tools, voice] { panel.addArrangedSubview(item) }
        view.addSubview(panel)
        let height = view.heightAnchor.constraint(equalToConstant: 198)
        keyboardHeight = height
        height.priority = .defaultHigh
        let leading = panel.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 5)
        let trailing = panel.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -5)
        panelLeading = leading
        panelTrailing = trailing
        let reviewHeight = review.heightAnchor.constraint(equalToConstant: 57)
        reviewHeight.priority = UILayoutPriority(999)
        NSLayoutConstraint.activate([
            height, reviewHeight,
            header.heightAnchor.constraint(equalToConstant: 40),
            leading,
            trailing,
            panel.topAnchor.constraint(equalTo: view.topAnchor, constant: 2),
            panel.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -6)
        ])
        refresh()
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        refresh()
    }

    private var cycle: Task<Void, Never>?
    private var queued = false
    private let badge = UILabel()

    private func showPhase(_ phase: VoiceWave.Phase) {
        voice.phase = phase
        let text: String
        switch phase {
        case .idle: text = draft.text.isEmpty ? "轻点波形开始" : "轻点波形继续"
        case .connecting: text = "连接中 · 轻点取消"
        case .listening: text = "听写中 · 轻点结束"
        case .finishing: text = queued ? "已预约下一轮 · 轻点取消" : "处理中 · 轻点预约下一轮"
        }
        voice.caption.text = text
        voice.accessibilityLabel = text
        badge.text = "模拟演示"
        mode.isEnabled = phase == .idle
        let editable = phase == .idle && !draft.text.isEmpty
        writeButton.isEnabled = editable
        undoButton.isEnabled = editable
    }

    @objc private func waveTapped() {
        switch voice.phase {
        case .idle: beginDemo()
        case .connecting:
            cancelCycle()
            refresh()
        case .listening:
            finishDemo()
        case .finishing:
            queued.toggle()
            showPhase(.finishing)
        }
    }

    private func cancelCycle() {
        cycle?.cancel()
        cycle = nil
        queued = false
        showPhase(.idle)
    }

    // Local, deterministic interaction preview. No microphone or network access.
    private func beginDemo() {
        showPhase(.connecting)
        cycle = Task { [weak self] in
            do {
                try await Task.sleep(nanoseconds: 1_300_000_000)
                guard let self else { return }
                showPhase(.listening)
                for tick in 0..<120 {
                    try await Task.sleep(nanoseconds: 100_000_000)
                    voice.level = 0.15 + 0.7 * abs(sin(Double(tick)*0.38))
                    if tick == 10 {
                        if draft.text.isEmpty { draft.insert() }
                        else if draft.text == Draft.sample { draft.revise() }
                        else { draft.append(Draft.sample) }
                        refresh()
                    }
                }
                finishDemo()
            } catch { return }
        }
    }

    private func finishDemo() {
        cycle?.cancel()
        showPhase(.finishing)
        cycle = Task { [weak self] in
            do { try await Task.sleep(nanoseconds: 2_500_000_000) } catch { return }
            guard let self else { return }
            let again = queued
            queued = false
            showPhase(.idle)
            refresh()
            if again && view.window != nil { beginDemo() }
        }
    }

    private func tool(_ title: String, _ icon: String, _ action: Selector) -> UIButton {
        var config = UIButton.Configuration.filled()
        config.title = title
        config.image = UIImage(systemName: icon)
        config.imagePadding = 6
        config.baseBackgroundColor = surface
        config.baseForegroundColor = .label
        config.cornerStyle = .large
        config.contentInsets = .init(top: 2, leading: 3, bottom: 2, trailing: 3)
        let button = UIButton(configuration: config)
        button.addTarget(self, action: action, for: .touchUpInside)
        return button
    }

    @objc private func toggleDebug() {
        if debugging { endTests() }
        debugging.toggle()
        refresh()
    }
    private func endTests() {
        if probe != nil { finishProbe("已停止") }
    }
    private var probe: WKWebView?
    private var meter: NSKeyValueObservation?
    @objc private func testMic() {
        if probe != nil { finishProbe("已停止"); return }
        preview.text = "加载中 · 完全访问 \(hasFullAccess)"
        let config = WKWebViewConfiguration()
        config.allowsInlineMediaPlayback = true
        config.mediaTypesRequiringUserActionForPlayback = []
        let web = WKWebView(frame: CGRect(x: 0, y: 0, width: 2, height: 2), configuration: config)
        probe = web
        meter = web.observe(\.title, options: [.new]) { [weak self] web, _ in
            guard let self, self.probe === web, let title = web.title else { return }
            self.preview.text = title
        }
        web.uiDelegate = self
        web.navigationDelegate = self
        view.addSubview(web)
        web.loadHTMLString(Self.page, baseURL: URL(string: "https://wooc.invalid/"))
        DispatchQueue.main.asyncAfter(deadline: .now() + 18) { [weak self, weak web] in
            guard let web, self?.probe === web else { return }
            self?.finishProbe("超时")
        }
    }
    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        refresh()
    }
    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        cancelCycle()
        endTests()
        debugging = false
        refresh()
    }
    private func finishProbe(_ result: String) {
        meter = nil
        probe?.evaluateJavaScript("window.stopMic?.()")
        probe?.removeFromSuperview()
        probe = nil
        preview.text = "Mic " + result
    }
    private static let page = """
    <meta name="viewport" content="width=device-width">
    <script>
    async function run() {
      let stream, ctx, stopped = false
      window.stopMic = () => {
        stopped = true
        stream?.getTracks().forEach(t => t.stop())
        if (ctx && ctx.state !== 'closed') ctx.close()
      }
      try {
        if (!navigator.mediaDevices?.getUserMedia) return 'no getUserMedia secure=' + isSecureContext
        stream = await navigator.mediaDevices.getUserMedia({audio:true})
        if (stopped) return 'cancelled'
        const label = stream.getAudioTracks()[0].label
        const device = /mock/i.test(label) ? '模拟音源' : (label ? '非 Mock 标签' : '未知音源')
        document.title = device
        ctx = new AudioContext()
        const source = ctx.createMediaStreamSource(stream)
        const node = ctx.createScriptProcessor(2048,1,1)
        let frames=0, peak=0, active=0
        node.onaudioprocess = e => {
          const samples = e.inputBuffer.getChannelData(0)
          let max = 0
          for (const v of samples) max = Math.max(max, Math.abs(v))
          peak = Math.max(peak,max)
          if (max > 0.0001) active++
          frames += samples.length
        }
        source.connect(node)
        node.connect(ctx.destination)
        ctx.resume()
        for (let i=0; i<10 && !stopped; i++) {
          await new Promise(r => setTimeout(r,500))
          document.title = device+' · 测量中，点击可停止 '+(5-i*0.5)+'s · 峰值 '+peak.toFixed(4)
        }
        return device+' '+ctx.sampleRate+'Hz n='+frames+' active='+active+' peak='+peak.toFixed(6)
      } catch(e) { return e.name+' '+e.message }
      finally { window.stopMic() }
    }
    </script>
    """
    private func refresh() {
        tools.isHidden = !debugging
        voice.isHidden = debugging
        review.isHidden = !debugging && draft.text.isEmpty
        let compact = traitCollection.verticalSizeClass == .compact
        let wide = view.bounds.width >= 700
        let base: CGFloat = debugging ? 234 : (draft.text.isEmpty ? 198 : 261)
        keyboardHeight?.constant = compact ? min(base, 168) : (wide ? base + 24 : base)
        var leading: CGFloat = 5
        var trailing: CGFloat = 5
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
        preview.text = draft.text.isEmpty ? "选择一项测试" : draft.text
        preview.textColor = draft.text.isEmpty ? .secondaryLabel : .label
        writeButton.isEnabled = !draft.text.isEmpty
        undoButton.isEnabled = !draft.text.isEmpty
        showPhase(voice.phase)
        var config = UIButton.Configuration.tinted()
        config.title = debugging ? "完成" : "调试"
        config.image = UIImage(systemName: debugging ? "checkmark" : "slider.horizontal.3",
                               withConfiguration: UIImage.SymbolConfiguration(pointSize: 13))
        config.imagePadding = 4
        config.cornerStyle = .capsule
        config.baseForegroundColor = .label
        config.contentInsets = .init(top: 6, leading: 3, bottom: 6, trailing: 3)
        config.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { incoming in
            var result = incoming
            result.font = .systemFont(ofSize: 14, weight: .medium)
            return result
        }
        mode.configuration = config
    }
    @objc private func sample() { draft.insert(); refresh() }
    @objc private func revise() { draft.revise(); refresh() }
    @objc private func undo() { draft.undo(); refresh() }
    @objc private func commit() {
        guard !draft.text.isEmpty else { return }
        textDocumentProxy.insertText(draft.text)
        draft.reset()
        refresh()
    }
}

extension Keyboard: WKUIDelegate, WKNavigationDelegate {
    func webView(_ webView: WKWebView, requestMediaCapturePermissionFor origin: WKSecurityOrigin,
                 initiatedByFrame frame: WKFrameInfo, type: WKMediaCaptureType,
                 decisionHandler: @escaping (WKPermissionDecision) -> Void) {
        let allow = probe === webView && origin.host == "wooc.invalid" && origin.protocol == "https"
            && frame.isMainFrame && type == .microphone
        decisionHandler(allow ? .grant : .deny)
    }
    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        guard probe === webView else { return }
        preview.text = "请求麦克风…"
        webView.callAsyncJavaScript("return await run()", arguments: [:], in: nil, in: .page) {
            [weak self, weak webView] result in
            guard let self, let webView, self.probe === webView else { return }
            switch result {
            case .success(let value): self.finishProbe(value as? String ?? "无结果")
            case .failure(let error): self.finishProbe(error.localizedDescription)
            }
        }
    }
    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        if probe === webView { finishProbe("WebKit 进程退出") }
    }
}
#endif
