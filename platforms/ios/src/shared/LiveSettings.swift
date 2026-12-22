import Foundation

enum SpeechEagerness: String, Codable, Equatable {
    case low
    case medium
    case high

    static func from(percent: Int) -> SpeechEagerness {
        switch percent {
        case ...33: return .low
        case 34...66: return .medium
        default: return .high
        }
    }

    var label: String {
        switch self {
        case .low: return "听写优先"
        case .medium: return "结合上下文"
        case .high: return "更快接话"
        }
    }

    var policy: String {
        switch self {
        case .low:
            return "听写优先。只有用户明确要求你回答，或明确询问本轮已写文字的内容、准确性或措辞，才允许回答或建议。其余疑问句、反问、自言自语、需求讨论、以及“帮我看看…”“你看看…”“测试一下”等发给别人的话都当正文照写。例：“这个咋调整？”“你觉得呢？”“你看看帮我排查下日志”“测试一下”均照写。“我刚才写的时间对吗？”才回答。意图不清时照写，不追问。"
        case .medium:
            return "只在明确向你提问或上下文清楚表明用户在讨论本轮正文时回答。允许紧接上一次回答的直接追问。意图不清时照写。"
        case .high:
            return "用户向你提问、商量措辞或紧接着追问时可以及时简答。写给别人的问题和任务仍按正文输入。"
        }
    }
}

struct LiveSettings: Codable, Equatable {
    static let defaultModel = "gpt-live-1.2"
    static let defaultEditor = "gpt-6-luna"
    static let defaultPlayReplies = true
    static let defaultReplyPercent = 0
    static let defaultIdleSecs = 12
    static let defaultLimitSecs = 120
    static let defaultDebugLog = false

    static let replyPercentRange = 0...100
    static let idleSecsRange = 5...60
    static let limitSecsRange = 30...180

    var model: String = defaultModel
    var editor: String = defaultEditor
    var playReplies: Bool = defaultPlayReplies
    var replyPercent: Int = defaultReplyPercent
    var idleSecs: Int = defaultIdleSecs
    var limitSecs: Int = defaultLimitSecs
    var debugLog: Bool = defaultDebugLog

    enum CodingKeys: String, CodingKey {
        case model
        case editor
        case playReplies = "play_replies"
        case replyPercent = "reply_percent"
        case idleSecs = "idle_secs"
        case limitSecs = "limit_secs"
        case debugLog = "debug_log"
    }

    init(
        model: String = defaultModel,
        editor: String = defaultEditor,
        playReplies: Bool = defaultPlayReplies,
        replyPercent: Int = defaultReplyPercent,
        idleSecs: Int = defaultIdleSecs,
        limitSecs: Int = defaultLimitSecs,
        debugLog: Bool = defaultDebugLog
    ) {
        self.model = model
        self.editor = editor
        self.playReplies = playReplies
        self.replyPercent = replyPercent
        self.idleSecs = idleSecs
        self.limitSecs = limitSecs
        self.debugLog = debugLog
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        model = try container.decodeIfPresent(String.self, forKey: .model) ?? Self.defaultModel
        editor = try container.decodeIfPresent(String.self, forKey: .editor) ?? Self.defaultEditor
        playReplies = try container.decodeIfPresent(Bool.self, forKey: .playReplies) ?? Self.defaultPlayReplies
        replyPercent = try container.decodeIfPresent(Int.self, forKey: .replyPercent) ?? Self.defaultReplyPercent
        idleSecs = try container.decodeIfPresent(Int.self, forKey: .idleSecs) ?? Self.defaultIdleSecs
        limitSecs = try container.decodeIfPresent(Int.self, forKey: .limitSecs) ?? Self.defaultLimitSecs
        debugLog = try container.decodeIfPresent(Bool.self, forKey: .debugLog) ?? Self.defaultDebugLog
    }

    var clampedReplyPercent: Int {
        Self.clamp(replyPercent, to: Self.replyPercentRange)
    }

    var clampedIdleSecs: Int {
        Self.clamp(idleSecs, to: Self.idleSecsRange)
    }

    var clampedLimitSecs: Int {
        Self.clamp(limitSecs, to: Self.limitSecsRange)
    }

    var eagerness: SpeechEagerness {
        SpeechEagerness.from(percent: clampedReplyPercent)
    }

    var acknowledgementDelayMs: Int {
        (100 - clampedReplyPercent) * 8
    }

    var editorReasoningEffort: String? {
        if editor.hasPrefix("gpt-6")
            || editor.hasPrefix("gpt-5")
            || editor.hasPrefix("o3")
            || editor.hasPrefix("o4") {
            return "low"
        }
        return nil
    }

    var isValid: Bool {
        Self.isValidModelID(model) && model.hasPrefix("gpt-live") && Self.isValidModelID(editor)
    }

    func normalized() -> LiveSettings {
        LiveSettings(
            model: model.trimmingCharacters(in: .whitespacesAndNewlines),
            editor: editor.trimmingCharacters(in: .whitespacesAndNewlines),
            playReplies: playReplies,
            replyPercent: clampedReplyPercent,
            idleSecs: clampedIdleSecs,
            limitSecs: clampedLimitSecs,
            debugLog: debugLog
        )
    }

    static func isValidModelID(_ value: String) -> Bool {
        guard !value.isEmpty, value.count <= 101 else { return false }
        let bytes = Array(value.utf8)
        guard let first = bytes.first, isASCIIAlnum(first) else { return false }
        return bytes.allSatisfy { isASCIIAlnum($0) || $0 == 46 || $0 == 95 || $0 == 45 }
    }

    private static func isASCIIAlnum(_ byte: UInt8) -> Bool {
        (48...57).contains(byte) || (65...90).contains(byte) || (97...122).contains(byte)
    }

    private static func clamp(_ value: Int, to range: ClosedRange<Int>) -> Int {
        min(max(value, range.lowerBound), range.upperBound)
    }
}
