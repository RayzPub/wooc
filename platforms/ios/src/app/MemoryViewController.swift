import UIKit
import AVFoundation

/// Pure-voice management interface for personal glossary terms and reusable snippets.
final class MemoryViewController: UIViewController, UITableViewDataSource, UITableViewDelegate {
    private enum Section: Int, CaseIterable {
        case terms
        case snippets
    }

    private enum FilterMode: Int {
        case all = 0
        case terms = 1
        case snippets = 2
    }

    private let live = LiveSession(audio: NativeAudioSource(), sourceTag: "MEM")
    private var memory = KeyStore.loadMemory().sortedForDisplay()
    private var filterMode: FilterMode = .all
    private let onOpenSettings: (() -> Void)?

    private let statusLabel = UILabel()
    private var statusHeight: NSLayoutConstraint?
    private let filterControl = UISegmentedControl(items: ["全部", "专名", "常用信息"])
    private let tableView = UITableView(frame: .zero, style: .insetGrouped)
    private let wave = VoiceWave()
    private let footerLabel = UILabel()

    init(onOpenSettings: (() -> Void)? = nil) {
        self.onOpenSettings = onOpenSettings
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "词库与常用信息"
        view.backgroundColor = .systemGroupedBackground

        if navigationController?.viewControllers.first === self {
            navigationItem.rightBarButtonItem = UIBarButtonItem(
                title: "完成",
                style: .done,
                target: self,
                action: #selector(closeTapped)
            )
        }

        statusLabel.numberOfLines = 2
        statusLabel.lineBreakMode = .byTruncatingTail
        statusLabel.font = .preferredFont(forTextStyle: .subheadline)
        statusLabel.adjustsFontForContentSizeCategory = true
        statusLabel.textColor = .secondaryLabel
        statusLabel.text = "轻点下方波形，直接说出要记住的专名、易错词或常用信息。"
        statusLabel.translatesAutoresizingMaskIntoConstraints = false
        let fixedStatusHeight = statusLabel.heightAnchor.constraint(
            equalToConstant: Self.fixedStatusHeight(for: statusLabel.font)
        )
        statusHeight = fixedStatusHeight
        fixedStatusHeight.isActive = true

        filterControl.selectedSegmentIndex = 0
        filterControl.translatesAutoresizingMaskIntoConstraints = false
        filterControl.addTarget(self, action: #selector(filterChanged), for: .valueChanged)

        tableView.dataSource = self
        tableView.delegate = self
        tableView.backgroundColor = .systemGroupedBackground
        tableView.translatesAutoresizingMaskIntoConstraints = false

        wave.accessibilityIdentifier = "memory-live-wave"
        wave.caption.text = "轻点波形开始语音管理"
        wave.accessibilityLabel = wave.caption.text
        wave.translatesAutoresizingMaskIntoConstraints = false
        wave.addTarget(self, action: #selector(waveTapped), for: .touchUpInside)

        footerLabel.text = "纯语音管理 · 支持分类、置顶与「把剪贴板存为…」· 请勿保存密码或密钥"
        footerLabel.font = .preferredFont(forTextStyle: .caption1)
        footerLabel.adjustsFontForContentSizeCategory = true
        footerLabel.textColor = .tertiaryLabel
        footerLabel.textAlignment = .center
        footerLabel.numberOfLines = 0
        footerLabel.translatesAutoresizingMaskIntoConstraints = false

        view.addSubview(statusLabel)
        view.addSubview(filterControl)
        view.addSubview(tableView)
        view.addSubview(wave)
        view.addSubview(footerLabel)

        let margins = view.layoutMarginsGuide
        NSLayoutConstraint.activate([
            statusLabel.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 10),
            statusLabel.leadingAnchor.constraint(equalTo: margins.leadingAnchor),
            statusLabel.trailingAnchor.constraint(equalTo: margins.trailingAnchor),

            filterControl.topAnchor.constraint(equalTo: statusLabel.bottomAnchor, constant: 8),
            filterControl.leadingAnchor.constraint(equalTo: margins.leadingAnchor),
            filterControl.trailingAnchor.constraint(equalTo: margins.trailingAnchor),

            tableView.topAnchor.constraint(equalTo: filterControl.bottomAnchor, constant: 6),
            tableView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            tableView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            tableView.bottomAnchor.constraint(equalTo: wave.topAnchor, constant: -10),

            wave.leadingAnchor.constraint(equalTo: margins.leadingAnchor),
            wave.trailingAnchor.constraint(equalTo: margins.trailingAnchor),
            wave.heightAnchor.constraint(equalToConstant: 120),
            wave.bottomAnchor.constraint(equalTo: footerLabel.topAnchor, constant: -8),

            footerLabel.leadingAnchor.constraint(equalTo: margins.leadingAnchor),
            footerLabel.trailingAnchor.constraint(equalTo: margins.trailingAnchor),
            footerLabel.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -10)
        ])

        live.readClipboard = { UIPasteboard.general.string }
        live.saveMemory = { book in
            KeyStore.saveMemory(book) == errSecSuccess
        }
        live.memoryChanged = { [weak self] updated in
            guard let self else { return }
            self.memory = updated.sortedForDisplay()
            self.tableView.reloadData()
        }
        live.levelChanged = { [weak self] level in
            self?.wave.level = level
        }
        live.update = { [weak self] _, status in
            guard let self else { return }
            self.applyStatus(status)
            self.refreshWave()
            if !self.live.active {
                self.memory = KeyStore.loadMemory().sortedForDisplay()
                self.tableView.reloadData()
            }
        }

        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleInterruption),
            name: AVAudioSession.interruptionNotification,
            object: nil
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleBackground),
            name: UIApplication.didEnterBackgroundNotification,
            object: nil
        )
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        memory = KeyStore.loadMemory().sortedForDisplay()
        tableView.reloadData()
        refreshWave()
    }

    @objc private func filterChanged() {
        filterMode = FilterMode(rawValue: filterControl.selectedSegmentIndex) ?? .all
        tableView.reloadData()
    }

    private var visibleSections: [Section] {
        switch filterMode {
        case .all: return [.terms, .snippets]
        case .terms: return [.terms]
        case .snippets: return [.snippets]
        }
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        if live.active {
            live.stop("已结束语音管理")
        }
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        statusHeight?.constant = Self.fixedStatusHeight(for: statusLabel.font)
    }

    @objc private func closeTapped() {
        if live.active {
            live.stop("已结束语音管理")
        }
        dismiss(animated: true)
    }

    @objc private func handleInterruption() {
        if live.active {
            live.stop("音频中断，已停止")
        }
    }

    @objc private func handleBackground() {
        if live.active {
            live.stop("已切到后台，语音管理已停止")
        }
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
        let key = KeyStore.load()
        guard !key.isEmpty else {
            applyStatus("未设置 API Key，请先在「设置」中保存。")
            if let onOpenSettings {
                dismiss(animated: true) { onOpenSettings() }
            }
            return
        }
        let settings = KeyStore.loadSettings()
        memory = KeyStore.loadMemory()
        tableView.reloadData()
        live.startMemoryManager(key: key, settings: settings, memory: memory)
        refreshWave()
    }

    private func applyStatus(_ text: String) {
        let resolved = text.isEmpty
            ? "轻点下方波形，直接说出要记住的专名、易错词或常用信息。"
            : text
        let isStreaming = resolved.hasPrefix("听到 · ")
            || resolved.hasPrefix("记录 · ")
            || resolved.hasPrefix("助手 · ")
        if isStreaming {
            statusLabel.numberOfLines = 1
            statusLabel.lineBreakMode = .byTruncatingHead
        } else {
            statusLabel.numberOfLines = 2
            statusLabel.lineBreakMode = .byTruncatingTail
        }
        statusLabel.text = resolved
    }

    private func refreshWave() {
        let phase = live.phase
        wave.phase = phase
        if phase != .listening {
            wave.level = 0
        }
        let caption: String
        switch phase {
        case .idle: caption = "轻点波形开始语音管理"
        case .connecting: caption = "连接中 · 轻点取消"
        case .listening: caption = "聆听中 · 轻点结束"
        case .finishing: caption = "保存中 · 轻点取消"
        }
        wave.caption.text = caption
        wave.accessibilityLabel = caption
    }

    private static func fixedStatusHeight(for font: UIFont) -> CGFloat {
        ceil(font.lineHeight * 2) + 2
    }

    // MARK: - UITableViewDataSource

    func numberOfSections(in tableView: UITableView) -> Int {
        memory.isEmpty ? 1 : visibleSections.count
    }

    func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        if memory.isEmpty { return 4 }
        let sec = visibleSections[section]
        switch sec {
        case .terms: return max(memory.terms.count, 1)
        case .snippets: return max(memory.snippets.count, 1)
        }
    }

    func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? {
        if memory.isEmpty { return "试试直接这样说" }
        let sec = visibleSections[section]
        switch sec {
        case .terms: return "专名与易错纠偏（\(memory.terms.count)）"
        case .snippets: return "常用信息（\(memory.snippets.count)）"
        }
    }

    func tableView(_ tableView: UITableView, titleForFooterInSection section: Int) -> String? {
        if memory.isEmpty {
            return "已保存的词库会通过共享钥匙串自动同步到主应用与 wooc 键盘，并按置顶与热度动态注入。"
        }
        if section == visibleSections.count - 1 {
            return "新增、归类、置顶或删除都可以直接开口说；听写时自动按热度注入热词，常用信息按需检索。"
        }
        return nil
    }

    func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        if memory.isEmpty {
            let examples = [
                "「记住 Tailscale 和 Wooc，归到开发类」",
                "「我经常把‘设置’听成‘色纸’，记一条纠偏」",
                "「把 Wooc 置顶」",
                "「把剪贴板存成我的个人邮箱」"
            ]
            let cell = UITableViewCell(style: .default, reuseIdentifier: nil)
            cell.selectionStyle = .none
            cell.textLabel?.text = examples[indexPath.row]
            cell.textLabel?.font = .preferredFont(forTextStyle: .callout)
            cell.textLabel?.textColor = .secondaryLabel
            cell.textLabel?.numberOfLines = 0
            return cell
        }

        let sec = visibleSections[indexPath.section]
        switch sec {
        case .terms:
            if memory.terms.isEmpty {
                return makeEmptyRow("暂无专名词条，说出「记住 …」即可添加")
            }
            let entry = memory.terms[indexPath.row]
            let cell = UITableViewCell(style: .subtitle, reuseIdentifier: nil)
            cell.selectionStyle = .none
            cell.textLabel?.text = entry.pinned ? "★ \(entry.term)" : entry.term
            cell.textLabel?.font = .preferredFont(forTextStyle: .headline)
            cell.textLabel?.numberOfLines = 0
            var details = [String]()
            if !entry.category.isEmpty {
                details.append("[\(entry.category)]")
            }
            if !entry.aliases.isEmpty {
                details.append("易错：\(entry.aliases.joined(separator: "、"))")
            }
            if !entry.note.isEmpty {
                details.append(entry.note)
            }
            if entry.hits > 0 {
                details.append("用过 \(entry.hits) 次")
            }
            cell.detailTextLabel?.text = details.isEmpty ? nil : details.joined(separator: " · ")
            cell.detailTextLabel?.textColor = .secondaryLabel
            cell.detailTextLabel?.numberOfLines = 0
            return cell

        case .snippets:
            if memory.snippets.isEmpty {
                return makeEmptyRow("暂无常用信息，说出「把剪贴板存成…」或直接口述即可添加")
            }
            let entry = memory.snippets[indexPath.row]
            let cell = UITableViewCell(style: .subtitle, reuseIdentifier: nil)
            cell.selectionStyle = .none
            var titleParts = [entry.pinned ? "★ \(entry.label)" : entry.label]
            if !entry.category.isEmpty { titleParts.append("[\(entry.category)]") }
            if entry.hits > 0 { titleParts.append("· \(entry.hits) 次") }
            cell.textLabel?.text = titleParts.joined(separator: " ")
            cell.textLabel?.font = .preferredFont(forTextStyle: .subheadline)
            cell.textLabel?.textColor = .secondaryLabel
            cell.detailTextLabel?.text = entry.value
            cell.detailTextLabel?.font = .preferredFont(forTextStyle: .body)
            cell.detailTextLabel?.textColor = .label
            cell.detailTextLabel?.numberOfLines = 0
            return cell
        }
    }

    private func makeEmptyRow(_ text: String) -> UITableViewCell {
        let cell = UITableViewCell(style: .default, reuseIdentifier: nil)
        cell.selectionStyle = .none
        cell.textLabel?.text = text
        cell.textLabel?.font = .preferredFont(forTextStyle: .footnote)
        cell.textLabel?.textColor = .tertiaryLabel
        cell.textLabel?.numberOfLines = 0
        return cell
    }
}
