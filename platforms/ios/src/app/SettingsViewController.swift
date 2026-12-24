import UIKit

final class SettingsViewController: UITableViewController, UITextFieldDelegate {
    struct SaveResult {
        let newKey: String?
        let settings: LiveSettings
    }

    private enum Section: Int, CaseIterable {
        case apiKey
        case memory
        case modelAndAudio
        case thresholds
        case diagnostics
        case reset
    }

    private var hasStoredKey: Bool
    private var draft: LiveSettings
    private let onSave: (SaveResult) -> Void
    private let onDeleteKey: () -> Void

    private let apiKeyField = UITextField()
    private let modelField = UITextField()
    private let editorField = UITextField()
    private let playRepliesSwitch = UISwitch()
    private let debugLogSwitch = UISwitch()

    private let replyCell = ThresholdSliderCell(
        title: "接话积极性",
        hint: "0–33% 听写优先，34–66% 结合上下文，67–100% 更快接话",
        range: LiveSettings.replyPercentRange,
        sliderIdentifier: "settings-reply-percent"
    )
    private let idleCell = ThresholdSliderCell(
        title: "停顿后自动结束",
        hint: "结合句尾语境与音量判断；倒数 3 秒时继续说话可取消",
        range: LiveSettings.idleSecsRange,
        sliderIdentifier: "settings-idle-secs"
    )
    private let limitCell = ThresholdSliderCell(
        title: "每轮强制结束",
        hint: "从连接开始计时，到时自动断开以控制单轮时长",
        range: LiveSettings.limitSecsRange,
        sliderIdentifier: "settings-limit-secs"
    )

    init(
        hasStoredKey: Bool,
        settings: LiveSettings,
        onSave: @escaping (SaveResult) -> Void,
        onDeleteKey: @escaping () -> Void
    ) {
        self.hasStoredKey = hasStoredKey
        self.draft = settings.normalized()
        self.onSave = onSave
        self.onDeleteKey = onDeleteKey
        super.init(style: .insetGrouped)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "设置"
        tableView.keyboardDismissMode = .interactive
        tableView.estimatedRowHeight = 64
        tableView.rowHeight = UITableView.automaticDimension

        navigationItem.leftBarButtonItem = UIBarButtonItem(
            title: "取消",
            style: .plain,
            target: self,
            action: #selector(cancelTapped)
        )
        navigationItem.rightBarButtonItem = UIBarButtonItem(
            title: "保存",
            style: .done,
            target: self,
            action: #selector(saveTapped)
        )

        configureFields()
        syncControlsFromDraft()
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        tableView.reloadSections(IndexSet(integer: Section.memory.rawValue), with: .none)
    }

    private func configureFields() {
        apiKeyField.isSecureTextEntry = true
        apiKeyField.autocapitalizationType = .none
        apiKeyField.autocorrectionType = .no
        apiKeyField.spellCheckingType = .no
        apiKeyField.clearButtonMode = .whileEditing
        apiKeyField.returnKeyType = .done
        apiKeyField.font = .preferredFont(forTextStyle: .body)
        apiKeyField.adjustsFontForContentSizeCategory = true
        apiKeyField.accessibilityIdentifier = "settings-api-key"
        apiKeyField.delegate = self

        modelField.autocapitalizationType = .none
        modelField.autocorrectionType = .no
        modelField.spellCheckingType = .no
        modelField.clearButtonMode = .whileEditing
        modelField.returnKeyType = .done
        modelField.placeholder = LiveSettings.defaultModel
        modelField.font = .preferredFont(forTextStyle: .body)
        modelField.adjustsFontForContentSizeCategory = true
        modelField.accessibilityIdentifier = "settings-model"
        modelField.delegate = self

        editorField.autocapitalizationType = .none
        editorField.autocorrectionType = .no
        editorField.spellCheckingType = .no
        editorField.clearButtonMode = .whileEditing
        editorField.returnKeyType = .done
        editorField.placeholder = LiveSettings.defaultEditor
        editorField.font = .preferredFont(forTextStyle: .body)
        editorField.adjustsFontForContentSizeCategory = true
        editorField.accessibilityIdentifier = "settings-editor"
        editorField.delegate = self

        playRepliesSwitch.accessibilityIdentifier = "settings-play-replies"
        playRepliesSwitch.addTarget(self, action: #selector(playRepliesChanged), for: .valueChanged)

        debugLogSwitch.accessibilityIdentifier = "settings-debug-log"
        debugLogSwitch.addTarget(self, action: #selector(debugLogChanged), for: .valueChanged)

        replyCell.onChange = { [weak self] value in
            guard let self else { return }
            self.draft.replyPercent = value
            self.updateSliderLabels()
        }
        idleCell.onChange = { [weak self] value in
            guard let self else { return }
            self.draft.idleSecs = value
            self.updateSliderLabels()
        }
        limitCell.onChange = { [weak self] value in
            guard let self else { return }
            self.draft.limitSecs = value
            self.updateSliderLabels()
        }
    }

    private func syncControlsFromDraft() {
        apiKeyField.placeholder = hasStoredKey ? "已保存，留空沿用当前密钥" : "粘贴 sk- 开头的密钥"
        modelField.text = draft.model
        editorField.text = draft.editor
        playRepliesSwitch.isOn = draft.playReplies
        debugLogSwitch.isOn = draft.debugLog
        replyCell.setValue(draft.clampedReplyPercent)
        idleCell.setValue(draft.clampedIdleSecs)
        limitCell.setValue(draft.clampedLimitSecs)
        updateSliderLabels()
    }

    private func updateSliderLabels() {
        let percent = draft.clampedReplyPercent
        replyCell.setDetail("\(percent)% · \(draft.eagerness.label)")
        idleCell.setDetail("约 \(draft.clampedIdleSecs) 秒")
        limitCell.setDetail("\(draft.clampedLimitSecs) 秒")
    }

    @objc private func playRepliesChanged() {
        draft.playReplies = playRepliesSwitch.isOn
    }

    @objc private func debugLogChanged() {
        draft.debugLog = debugLogSwitch.isOn
    }

    @objc private func cancelTapped() {
        dismiss(animated: true)
    }

    @objc private func saveTapped() {
        view.endEditing(true)
        let enteredKey = apiKeyField.text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !enteredKey.isEmpty {
            let validKey = enteredKey.count <= 515 && enteredKey.utf8.allSatisfy { (33...126).contains($0) }
            guard validKey else {
                showValidationError("请输入有效的 OpenAI API Key。")
                return
            }
        }
        let enteredModel = modelField.text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let enteredEditor = editorField.text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        var next = draft
        next.model = enteredModel
        next.editor = enteredEditor.isEmpty ? LiveSettings.defaultEditor : enteredEditor
        next.playReplies = playRepliesSwitch.isOn
        next.debugLog = debugLogSwitch.isOn
        next = next.normalized()
        guard next.isValid else {
            showValidationError("模型 ID 无效，GPT Live 模型需以 gpt-live 开头，编辑模型需为有效的模型名称。")
            return
        }
        onSave(SaveResult(newKey: enteredKey.isEmpty ? nil : enteredKey, settings: next))
        dismiss(animated: true)
    }

    private func showValidationError(_ message: String) {
        let alert = UIAlertController(title: "无法保存", message: message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "知道了", style: .default))
        present(alert, animated: true)
    }

    private func confirmDeleteKey() {
        let alert = UIAlertController(
            title: "移除密钥",
            message: "确定删除本机保存的 OpenAI API Key？主应用和键盘都将无法听写，直到重新填写。",
            preferredStyle: .alert
        )
        alert.addAction(UIAlertAction(title: "取消", style: .cancel))
        alert.addAction(UIAlertAction(title: "移除密钥", style: .destructive) { [weak self] _ in
            guard let self else { return }
            self.onDeleteKey()
            self.hasStoredKey = false
            self.apiKeyField.text = ""
            self.apiKeyField.placeholder = "粘贴 sk- 开头的密钥"
            self.tableView.reloadSections(IndexSet(integer: Section.apiKey.rawValue), with: .automatic)
        })
        present(alert, animated: true)
    }

    private func resetDefaults() {
        draft = LiveSettings()
        syncControlsFromDraft()
    }

    func textFieldShouldReturn(_ textField: UITextField) -> Bool {
        textField.resignFirstResponder()
        return true
    }

    // MARK: - UITableViewDataSource

    override func numberOfSections(in tableView: UITableView) -> Int {
        Section.allCases.count
    }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        guard let sec = Section(rawValue: section) else { return 0 }
        switch sec {
        case .apiKey: return hasStoredKey ? 2 : 1
        case .memory: return 1
        case .modelAndAudio: return 3
        case .thresholds: return 3
        case .diagnostics: return 2
        case .reset: return 1
        }
    }

    override func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? {
        guard let sec = Section(rawValue: section) else { return nil }
        switch sec {
        case .apiKey: return hasStoredKey ? "OpenAI API Key · 已保存" : "OpenAI API Key"
        case .memory: return "个人词库与常用信息"
        case .modelAndAudio: return "模型与语音"
        case .thresholds: return "接话与结束阈值"
        case .diagnostics: return "诊断日志"
        case .reset: return nil
        }
    }

    override func tableView(_ tableView: UITableView, titleForFooterInSection section: Int) -> String? {
        guard let sec = Section(rawValue: section) else { return nil }
        switch sec {
        case .apiKey:
            return nil
        case .memory:
            return "通过语音管理专有名词、易错纠偏与常用信息，主应用与键盘共用。"
        case .modelAndAudio:
            return "「播放 Live 语音回复」仅在独立主应用生效；键盘模式固定关闭语音回复，仅以文字显示。"
        case .thresholds:
            return "密钥与设置保存在共享钥匙串，供主应用与键盘共用。语音由 OpenAI 按量计费。"
        case .diagnostics:
            return "默认关闭。开启后记录主应用与键盘的最近会话事件、服务端错误和写入状态（不含密钥与音频）。"
        case .reset:
            return nil
        }
    }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        guard let sec = Section(rawValue: indexPath.section) else { return UITableViewCell() }
        switch sec {
        case .apiKey:
            if indexPath.row == 0 {
                return makeFieldCell(label: nil, field: apiKeyField)
            }
            let cell = UITableViewCell(style: .default, reuseIdentifier: nil)
            cell.textLabel?.text = "移除密钥"
            cell.textLabel?.textColor = .systemRed
            cell.textLabel?.textAlignment = .center
            cell.accessibilityIdentifier = "settings-delete-key"
            return cell
        case .memory:
            let cell = UITableViewCell(style: .value1, reuseIdentifier: nil)
            cell.textLabel?.text = "语音管理词库"
            cell.detailTextLabel?.text = KeyStore.loadMemory().countSummary
            cell.accessoryType = .disclosureIndicator
            cell.accessibilityIdentifier = "settings-open-memory"
            return cell
        case .modelAndAudio:
            if indexPath.row == 0 {
                return makeFieldCell(label: "GPT Live 模型", field: modelField)
            }
            if indexPath.row == 1 {
                return makeFieldCell(label: "编辑整理模型", field: editorField)
            }
            let cell = UITableViewCell(style: .default, reuseIdentifier: nil)
            cell.selectionStyle = .none
            cell.textLabel?.text = "播放 Live 语音回复"
            cell.textLabel?.numberOfLines = 0
            cell.accessoryView = playRepliesSwitch
            return cell
        case .thresholds:
            switch indexPath.row {
            case 0: return replyCell
            case 1: return idleCell
            default: return limitCell
            }
        case .diagnostics:
            if indexPath.row == 0 {
                let cell = UITableViewCell(style: .default, reuseIdentifier: nil)
                cell.selectionStyle = .none
                cell.textLabel?.text = "记录诊断日志"
                cell.accessoryView = debugLogSwitch
                return cell
            }
            let cell = UITableViewCell(style: .default, reuseIdentifier: nil)
            cell.textLabel?.text = "查看最近日志"
            cell.accessoryType = .disclosureIndicator
            cell.accessibilityIdentifier = "settings-view-logs"
            return cell
        case .reset:
            let cell = UITableViewCell(style: .default, reuseIdentifier: nil)
            cell.textLabel?.text = "恢复默认阈值"
            cell.textLabel?.textColor = view.tintColor
            cell.textLabel?.textAlignment = .center
            cell.accessibilityIdentifier = "settings-reset-defaults"
            return cell
        }
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        guard let sec = Section(rawValue: indexPath.section) else { return }
        switch sec {
        case .apiKey where indexPath.row == 1:
            confirmDeleteKey()
        case .memory:
            navigationController?.pushViewController(MemoryViewController(), animated: true)
        case .diagnostics where indexPath.row == 1:
            navigationController?.pushViewController(LogViewController(), animated: true)
        case .reset:
            resetDefaults()
        default:
            break
        }
    }

    private func makeFieldCell(label: String?, field: UITextField) -> UITableViewCell {
        let cell = UITableViewCell(style: .default, reuseIdentifier: nil)
        cell.selectionStyle = .none
        field.removeFromSuperview()
        field.translatesAutoresizingMaskIntoConstraints = false

        let stack = UIStackView()
        stack.axis = .vertical
        stack.spacing = 6
        stack.translatesAutoresizingMaskIntoConstraints = false
        if let label {
            let title = UILabel()
            title.text = label
            title.font = .preferredFont(forTextStyle: .footnote)
            title.adjustsFontForContentSizeCategory = true
            title.textColor = .secondaryLabel
            stack.addArrangedSubview(title)
        }
        stack.addArrangedSubview(field)
        cell.contentView.addSubview(stack)
        NSLayoutConstraint.activate([
            field.heightAnchor.constraint(greaterThanOrEqualToConstant: 32),
            stack.topAnchor.constraint(equalTo: cell.contentView.layoutMarginsGuide.topAnchor, constant: 2),
            stack.bottomAnchor.constraint(equalTo: cell.contentView.layoutMarginsGuide.bottomAnchor, constant: -2),
            stack.leadingAnchor.constraint(equalTo: cell.contentView.layoutMarginsGuide.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: cell.contentView.layoutMarginsGuide.trailingAnchor)
        ])
        return cell
    }
}

private final class ThresholdSliderCell: UITableViewCell {
    private let titleLabel = UILabel()
    private let detailLabel = UILabel()
    private let slider = UISlider()
    private let hintLabel = UILabel()
    private let range: ClosedRange<Int>
    var onChange: ((Int) -> Void)?

    init(title: String, hint: String, range: ClosedRange<Int>, sliderIdentifier: String) {
        self.range = range
        super.init(style: .default, reuseIdentifier: nil)
        selectionStyle = .none

        titleLabel.text = title
        titleLabel.font = .preferredFont(forTextStyle: .body)
        titleLabel.adjustsFontForContentSizeCategory = true
        titleLabel.setContentCompressionResistancePriority(.required, for: .horizontal)

        detailLabel.font = .monospacedDigitSystemFont(ofSize: 15, weight: .medium)
        detailLabel.textColor = .tintColor
        detailLabel.textAlignment = .right
        detailLabel.adjustsFontForContentSizeCategory = true

        let header = UIStackView(arrangedSubviews: [titleLabel, detailLabel])
        header.axis = .horizontal
        header.alignment = .firstBaseline
        header.spacing = 8

        slider.minimumValue = Float(range.lowerBound)
        slider.maximumValue = Float(range.upperBound)
        slider.isContinuous = true
        slider.accessibilityIdentifier = sliderIdentifier
        slider.accessibilityLabel = title
        slider.addTarget(self, action: #selector(sliderChanged), for: .valueChanged)

        hintLabel.text = hint
        hintLabel.font = .preferredFont(forTextStyle: .caption1)
        hintLabel.adjustsFontForContentSizeCategory = true
        hintLabel.textColor = .secondaryLabel
        hintLabel.numberOfLines = 0

        let stack = UIStackView(arrangedSubviews: [header, slider, hintLabel])
        stack.axis = .vertical
        stack.spacing = 8
        stack.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: contentView.layoutMarginsGuide.topAnchor, constant: 4),
            stack.bottomAnchor.constraint(equalTo: contentView.layoutMarginsGuide.bottomAnchor, constant: -4),
            stack.leadingAnchor.constraint(equalTo: contentView.layoutMarginsGuide.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: contentView.layoutMarginsGuide.trailingAnchor)
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func setValue(_ value: Int) {
        let clamped = min(max(value, range.lowerBound), range.upperBound)
        slider.value = Float(clamped)
    }

    func setDetail(_ text: String) {
        detailLabel.text = text
        slider.accessibilityValue = text
    }

    @objc private func sliderChanged() {
        let stepped = Int(slider.value.rounded())
        let clamped = min(max(stepped, range.lowerBound), range.upperBound)
        slider.value = Float(clamped)
        onChange?(clamped)
    }
}

private final class LogViewController: UIViewController {
    private let textView = UITextView()

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "诊断日志"
        view.backgroundColor = .systemBackground

        navigationItem.rightBarButtonItems = [
            UIBarButtonItem(title: "复制", style: .done, target: self, action: #selector(copyTapped)),
            UIBarButtonItem(title: "清空", style: .plain, target: self, action: #selector(clearTapped))
        ]

        textView.isEditable = false
        textView.font = .monospacedSystemFont(ofSize: 12, weight: .regular)
        textView.textColor = .label
        textView.backgroundColor = .secondarySystemBackground
        textView.textContainerInset = UIEdgeInsets(top: 12, left: 10, bottom: 12, right: 10)
        textView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(textView)

        NSLayoutConstraint.activate([
            textView.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            textView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            textView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            textView.bottomAnchor.constraint(equalTo: view.bottomAnchor)
        ])

        reloadLogs()
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        reloadLogs()
    }

    private func reloadLogs() {
        let content = LiveLog.shared.readAll()
        textView.text = content.isEmpty ? "暂无日志。完成一次主应用或键盘听写后再打开此页。" : content
        let length = (textView.text as NSString).length
        if length > 0 {
            textView.scrollRangeToVisible(NSRange(location: length - 1, length: 1))
        }
    }

    @objc private func copyTapped() {
        let content = LiveLog.shared.readAll()
        guard !content.isEmpty else { return }
        UIPasteboard.general.string = content
        let prevTitle = title
        title = "已复制"
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { [weak self] in
            if self?.title == "已复制" { self?.title = prevTitle }
        }
    }

    @objc private func clearTapped() {
        LiveLog.shared.clear()
        reloadLogs()
    }
}
