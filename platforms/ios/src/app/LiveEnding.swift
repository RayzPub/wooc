import Foundation

enum LiveEndingCheck: Equatable {
    case listen
    case warn(seconds: Int, isHardLimit: Bool)
    case finish
    case force
}

/// Port of src/desktop/ending.rs: tracks transcript cues and sustained audio
/// energy to decide when an idle pause should end the current turn.
struct LiveEnding {
    private static let thinkingCues = [
        "等一下", "等等", "让我想想", "我想一下", "我想想",
        "先别结束", "还没说完", "没说完", "还没说完呢",
        "我说错了", "不对", "应该是", "改成", "换成", "改为",
        "我是说", "怎么说呢", "呃", "嗯"
    ]
    private static let finishCues = [
        "就这些", "先这样", "说完了", "我说完了",
        "到此为止", "结束输入", "结束口述", "可以结束了"
    ]
    private static let continuationCues = [
        "然后", "因为", "还有", "但是", "比如", "接下来",
        "第一点", "以及", "如果", "所以", "或者", "另外",
        "第二点", "第三点", "一方面", "包括",
        "，", "、", "：", ",", ":"
    ]
    private static let trailingPunctuation = CharacterSet.whitespacesAndNewlines
        .union(CharacterSet(charactersIn: "。！？.!?…"))
    private static let boundaryCharacters: Set<Character> = ["，", "。", "！", ",", ".", "!", " "]

    private let wait: TimeInterval
    private var lastWords: TimeInterval
    private var lastSound: TimeInterval
    private var tail = ""
    private var loudSamples = 0
    private var floor = 0.0

    init(now: TimeInterval, idleSecs: Int) {
        self.wait = TimeInterval(min(max(idleSecs, LiveSettings.idleSecsRange.lowerBound),
                                     LiveSettings.idleSecsRange.upperBound))
        self.lastWords = now
        self.lastSound = now
    }

    mutating func transcript(at now: TimeInterval, delta: String) {
        if delta.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return
        }
        if now - lastWords >= 2.0, delta.contains(where: { $0.isLetter || $0.isNumber }) {
            tail.removeAll(keepingCapacity: true)
        }
        lastWords = now
        tail.append(delta)
        if tail.count > 32 {
            tail = String(tail.suffix(32))
        }
    }

    mutating func audio(at now: TimeInterval, pcm: Data) {
        let count = pcm.count / 2
        guard count > 0 else { return }
        var energy = 0.0
        pcm.withUnsafeBytes { bytes in
            for i in 0..<count {
                let raw = bytes.loadUnaligned(fromByteOffset: i * 2, as: Int16.self)
                let sample = Double(Int16(littleEndian: raw))
                energy += sample * sample
            }
        }
        let rms = sqrt(energy / Double(count))
        let active = rms >= max(floor * 2.2, 100.0)
        let baseRate = rms < floor ? 0.15 : 0.015
        let rate = count == 960 ? baseRate : (1.0 - pow(1.0 - baseRate, Double(count) / 960.0))
        floor += rate * (rms - floor)
        if active {
            loudSamples = min(loudSamples + count, 24000)
        } else {
            loudSamples = 0
        }
        // 2880 samples @ 24 kHz = 120 ms (3 x 40 ms frames, or 2 x 100 ms frames).
        if loudSamples >= 2880 {
            lastSound = now
        }
    }

    func deadline() -> TimeInterval {
        let raw = Self.trimEndWhitespace(tail)
        let cleaned = Self.trimEndPunctuation(raw)
        let waitSecs: TimeInterval
        if Self.thinkingCues.contains(where: { cleaned.hasSuffix($0) })
            || raw.hasSuffix("…")
            || raw.hasSuffix("...") {
            waitSecs = wait + min(max(wait, 10), 20)
        } else if !(raw.hasSuffix("？") || raw.hasSuffix("?"))
            && Self.finishCues.contains(where: { cue in
                guard cleaned.hasSuffix(cue) else { return false }
                let prefix = cleaned.dropLast(cue.count)
                return prefix.isEmpty || (prefix.last.map { Self.boundaryCharacters.contains($0) } ?? false)
            }) {
            waitSecs = min(wait, 5)
        } else if Self.continuationCues.contains(where: { cleaned.hasSuffix($0) }) {
            waitSecs = wait + min(wait, 10)
        } else {
            waitSecs = wait
        }
        let base = lastWords + waitSecs
        return min(max(base, lastSound + 4.0), base + 6.0)
    }

    static func check(now: TimeInterval, idle: TimeInterval, hard: TimeInterval) -> LiveEndingCheck {
        if now >= hard {
            return .force
        }
        if now >= idle {
            return .finish
        }
        let left = min(idle, hard) - now
        if left <= 3.0 {
            return .warn(seconds: max(1, Int(ceil(left))), isHardLimit: hard <= idle)
        }
        return .listen
    }

    private static func trimEndWhitespace(_ text: String) -> String {
        var end = text.endIndex
        while end > text.startIndex {
            let prev = text.index(before: end)
            if text[prev].isWhitespace {
                end = prev
            } else {
                break
            }
        }
        return String(text[..<end])
    }

    private static func trimEndPunctuation(_ text: String) -> String {
        var end = text.endIndex
        while end > text.startIndex {
            let prev = text.index(before: end)
            let scalars = text[prev].unicodeScalars
            if scalars.allSatisfy({ trailingPunctuation.contains($0) }) {
                end = prev
            } else {
                break
            }
        }
        return String(text[..<end])
    }
}
