// Run with swiftc src/shared/LiveSettings.swift src/app/LiveEnding.swift src/app/LiveDraft.swift tests/main.swift -o /tmp/wooc-live-test && /tmp/wooc-live-test
import Foundation

// MARK: - LiveSettings tests

let defaults = LiveSettings()
precondition(defaults.isValid)
precondition(defaults.model == "gpt-live-1.2")
precondition(defaults.editor == "gpt-6-luna")
precondition(defaults.playReplies == true)
precondition(defaults.replyPercent == 0)
precondition(defaults.idleSecs == 12)
precondition(defaults.limitSecs == 120)
precondition(defaults.debugLog == false)
precondition(defaults.eagerness == .low)
precondition(defaults.acknowledgementDelayMs == 800)

let custom = LiveSettings(
    model: " gpt-live-1.2 ",
    editor: "gpt-6-luna",
    playReplies: false,
    replyPercent: 150,
    idleSecs: 1,
    limitSecs: 999,
    debugLog: true
).normalized()
precondition(custom.isValid)
precondition(custom.model == "gpt-live-1.2")
precondition(custom.replyPercent == 100)
precondition(custom.idleSecs == 5)
precondition(custom.limitSecs == 180)
precondition(custom.debugLog == true)
precondition(custom.eagerness == .high)
precondition(custom.acknowledgementDelayMs == 0)

let encoded = try JSONEncoder().encode(custom)
let decoded = try JSONDecoder().decode(LiveSettings.self, from: encoded)
precondition(decoded == custom)

let medium = LiveSettings(replyPercent: 50)
precondition(medium.eagerness == .medium)
precondition(medium.acknowledgementDelayMs == 400)

precondition(!LiveSettings(model: "gpt-4o").isValid)
precondition(!LiveSettings(model: "gpt-live bad").isValid)

// MARK: - LiveDraft start event & tool tests

let defaultStart = try JSONSerialization.data(withJSONObject: LiveDraft.start)
precondition(!defaultStart.isEmpty)

let mutedStart = LiveDraft.startEvent(for: LiveSettings(playReplies: false, replyPercent: 75))
let mutedSession = mutedStart["session"] as! Event
precondition(mutedSession["speech_eagerness"] as? String == "high")
precondition((mutedSession["instructions"] as? String)?.contains("保持静默") == true)
let delegation = mutedSession["delegation"] as! Event
precondition(delegation["acknowledgement_delay_ms"] as? Int == 200)
let defaultResponses = (mutedSession["delegation"] as! Event)["responses"] as! Event
precondition((defaultResponses["reasoning"] as? Event)?["effort"] as? String == "low")

for (editor, expected) in [
    ("gpt-6-luna", "low"),
    ("gpt-5.4-nano", "low"),
    ("gpt-5-mini", "low"),
    ("gpt-6-astra", "low"),
    ("gpt-4.1-mini", nil)
] as [(String, String?)] {
    let ev = LiveDraft.startEvent(for: LiveSettings(editor: editor))
    let resp = ((ev["session"] as! Event)["delegation"] as! Event)["responses"] as! Event
    let effort = (resp["reasoning"] as? Event)?["effort"] as? String
    precondition(effort == expected, "Unexpected reasoning effort for \(editor): \(String(describing: effort))")
}

var draft = LiveDraft()
func begin(_ id: String) throws {
    _ = try draft.receive(["type": "session.delegation.created", "delegation": ["id": id]])
}
func call(_ id: String, _ name: String, _ args: String) throws -> Event? {
    let item = ["type": "function_call", "call_id": "c" + id, "name": name, "arguments": args]
    return try draft.receive(["type": "response.event", "delegation_id": id,
        "event": ["type": "response.output_item.done", "item": item] as Event])
}
try begin("1")
try begin("stale")
precondition(draft.hasPendingDelegations)
let first = try call("1", "append_text", #"{"text":"三点开会"}"#)
precondition(first?["type"] as? String == "response.item.create")
let firstOut = ((first?["item"] as? Event)?["output"] as? String) ?? ""
precondition(firstOut == #"{"ok":true}"#)
let duplicate = try call("1", "append_text", #"{"text":"三点开会"}"#)
precondition(duplicate == nil)
let done = try draft.receive(["type": "response.event", "delegation_id": "1", "event": ["type": "response.completed"]])
precondition(done?["type"] as? String == "response.create")
// Extra tool call on an already-handled delegation is safely ignored without throwing.
let extraCallItem = ["type": "function_call", "call_id": "c1_extra", "name": "answer_user", "arguments": #"{"text":"重复"}"#]
let extraReply = try draft.receive(["type": "response.event", "delegation_id": "1",
    "event": ["type": "response.output_item.done", "item": extraCallItem] as Event])
precondition(extraReply?["type"] as? String == "response.item.create")
precondition(draft.text == "三点开会" && draft.answer.isEmpty)
_ = try call("stale", "rewrite_text", #"{"text":"错误版本"}"#)
precondition(draft.text == "三点开会")
try begin("2")
let corrected = try call("2", "correct_text", #"{"original":"三","text":"五"}"#)
let correctedOut = ((corrected?["item"] as? Event)?["output"] as? String) ?? ""
precondition(correctedOut.contains(#""text":"五点开会""#))
precondition(draft.text == "五点开会")
try begin("3")
_ = try call("3", "undo_edit", "{}")
precondition(draft.text == "三点开会")
try begin("4")
_ = try call("4", "rewrite_text", #"{"text":"谢谢，谢谢"}"#)
try begin("5")
_ = try call("5", "correct_text", #"{"original":"谢谢","text":"多谢"}"#)
precondition(draft.text == "谢谢，谢谢")
try begin("6")
_ = try call("6", "answer_user", #"{"text":"收到"}"#)
precondition(draft.answer == "收到" && draft.text == "谢谢，谢谢")
try begin("7")
_ = try call("7", "suggest_text", #"{"text":"请大家明天五点开会，谢谢！"}"#)
precondition(draft.suggestion == "请大家明天五点开会，谢谢！" && draft.text == "谢谢，谢谢")
try begin("8")
_ = try call("8", "adopt_suggestion", "{}")
precondition(draft.text == "请大家明天五点开会，谢谢！" && draft.suggestion.isEmpty)

// Streaming function_call_arguments.delta & partial JSON extraction tests
precondition(LiveDraft.extractPartialJSONString(from: #"{"text":"明天"#, key: "text") == "明天")
precondition(LiveDraft.extractPartialJSONString(from: #"{"text":"明天下午\"五点\"开会。"}"#, key: "text") == "明天下午\"五点\"开会。")
precondition(LiveDraft.extractPartialJSONString(from: #"{"text":"截断\"#, key: "text") == "截断")
precondition(LiveDraft.extractPartialJSONString(from: #"{"text":"你好\u4e16\u754c"#, key: "text") == "你好世界")
precondition(LiveDraft.extractPartialJSONString(from: #"{"text":"半个\u4e"#, key: "text") == "半个")
precondition(LiveDraft.extractPartialJSONString(from: #"{"other":"x","text":"正文"}"#, key: "text") == "正文")
precondition(LiveDraft.extractPartialJSONString(from: #"{"te"#, key: "text") == nil)

try begin("9")
_ = try draft.receive([
    "type": "response.event", "delegation_id": "9",
    "event": ["type": "response.output_item.added",
              "item": ["id": "fc_9", "type": "function_call", "name": "append_text"] as Event] as Event
])
_ = try draft.receive([
    "type": "response.event", "delegation_id": "9",
    "event": ["type": "response.function_call_arguments.delta",
              "item_id": "fc_9", "delta": #"{"text":"补充"#] as Event
])
precondition(draft.streamingAppend == "补充")
_ = try draft.receive([
    "type": "response.event", "delegation_id": "9",
    "event": ["type": "response.function_call_arguments.delta",
              "item_id": "fc_9", "delta": #"一句。"}"#] as Event
])
precondition(draft.streamingAppend == "补充一句。")
// Finishing mode commits final edit without emitting follow-up response.item.create / response.create
let finishReply = try draft.receive([
    "type": "response.event", "delegation_id": "9",
    "event": ["type": "response.output_item.done",
              "item": ["id": "fc_9", "type": "function_call", "call_id": "c9",
                       "name": "append_text", "arguments": #"{"text":"补充一句。"}"#] as Event] as Event
], finishing: true)
precondition(finishReply == nil)
precondition(draft.streamingAppend.isEmpty)
precondition(draft.text == "请大家明天五点开会，谢谢！补充一句。")
let finishDone = try draft.receive([
    "type": "response.event", "delegation_id": "9",
    "event": ["type": "response.completed"]
], finishing: true)
precondition(finishDone == nil)

// MARK: - LiveEnding tests (ported from src/desktop/ending.rs)

func pcmFrame(_ byte: UInt8, byteCount: Int = 1920) -> Data {
    Data(repeating: byte, count: byteCount)
}

do {
    let start: TimeInterval = 100
    func at(_ n: Double) -> TimeInterval { start + n }
    var ending = LiveEnding(now: start, idleSecs: 12)
    precondition(ending.deadline() == at(12))
    ending.transcript(at: at(1), delta: "我们先做这个，然")
    ending.transcript(at: at(2), delta: "后")
    precondition(ending.deadline() == at(24))
    ending.transcript(at: at(4), delta: "开会。就这些。")
    precondition(LiveEnding.check(now: at(6), idle: ending.deadline(), hard: at(120)) == .warn(seconds: 3, isHardLimit: false))
    for _ in 0..<3 {
        ending.audio(at: at(8), pcm: pcmFrame(1))
    }
    precondition(LiveEnding.check(now: at(8), idle: ending.deadline(), hard: at(120)) == .listen)
    ending.transcript(at: at(9), delta: "再补一句。")
    precondition(LiveEnding.check(now: at(10), idle: ending.deadline(), hard: at(120)) == .listen)
    precondition(LiveEnding.check(now: at(21), idle: ending.deadline(), hard: at(120)) == .finish)
}

do {
    let start: TimeInterval = 200
    let cases: [(String, Double)] = [
        ("时间改成……", 24),
        ("等一下。", 24),
        ("还没说完", 24),
        ("我说完了？", 12),
        ("他说完了。", 12),
        ("请写“结束输入”", 12),
        ("结束口述。", 5),
        ("如果", 22)
    ]
    for (words, seconds) in cases {
        var ending = LiveEnding(now: start, idleSecs: 12)
        ending.transcript(at: start, delta: words)
        precondition(ending.deadline() == start + seconds, "Failed for \(words): got \(ending.deadline() - start)")
    }
    var ending = LiveEnding(now: start, idleSecs: 12)
    ending.transcript(at: start, delta: "会议改成")
    ending.transcript(at: start + 4, delta: "周五")
    precondition(ending.deadline() == start + 16)
}

do {
    let start: TimeInterval = 300
    var ending = LiveEnding(now: start, idleSecs: 12)
    for i in 0..<275 {
        ending.audio(at: start + Double(i) * 0.04, pcm: pcmFrame(1))
    }
    let now = start + 11
    ending.audio(at: now, pcm: pcmFrame(50))
    ending.audio(at: now, pcm: pcmFrame(1))
    precondition(ending.deadline() == start + 12)
    for _ in 0..<3 {
        ending.audio(at: now, pcm: pcmFrame(5))
    }
    precondition(ending.deadline() == now + 4)
}

do {
    // WebAudio 100 ms chunks (2400 samples = 4800 bytes): single click ignored, two chunks extend.
    let start: TimeInterval = 350
    var ending = LiveEnding(now: start, idleSecs: 12)
    let now = start + 11
    ending.audio(at: now, pcm: pcmFrame(50, byteCount: 4800))
    precondition(ending.deadline() == start + 12)
    ending.audio(at: now, pcm: pcmFrame(50, byteCount: 4800))
    precondition(ending.deadline() == now + 4)
}

do {
    let start: TimeInterval = 400
    func at(_ n: Double) -> TimeInterval { start + n }
    var ending = LiveEnding(now: start, idleSecs: 5)
    for t in 0...11 {
        ending.audio(at: at(Double(t)), pcm: pcmFrame(10))
        ending.transcript(at: at(Double(t)), delta: " ")
    }
    precondition(LiveEnding.check(now: at(11), idle: ending.deadline(), hard: at(30)) == .finish)
    ending.transcript(at: at(29), delta: "还在说话")
    precondition(LiveEnding.check(now: at(29), idle: ending.deadline(), hard: at(30)) == .warn(seconds: 1, isHardLimit: true))
    precondition(LiveEnding.check(now: at(30), idle: ending.deadline(), hard: at(30)) == .force)
}

// MARK: - LiveTextPatch & direct-write commit tests

do {
    let noop = LiveTextPatch.diff(from: "你好", to: "你好")
    precondition(noop.isEmpty && noop.deleteCount == 0)

    let append = LiveTextPatch.diff(from: "明天三点", to: "明天三点开会。")
    precondition(append.removed.isEmpty && append.inserted == "开会。")
    precondition(append.canApply(beforeInput: nil))
    precondition(append.canApply(beforeInput: ""))

    let correct = LiveTextPatch.diff(from: "周三出发，周三报到。", to: "周三出发，周五报到。")
    precondition(correct.removed == "三报到。" && correct.inserted == "五报到。")
    precondition(correct.deleteCount == 4)
    precondition(correct.canApply(beforeInput: "旧文本。周三出发，周三报到。"))
    precondition(!correct.canApply(beforeInput: "旧文本。周三出发，周三报到"))
    precondition(!correct.canApply(beforeInput: nil))

    let undoToEmpty = LiveTextPatch.diff(from: "三点开会。", to: "")
    precondition(undoToEmpty.removed == "三点开会。" && undoToEmpty.inserted.isEmpty)
    precondition(undoToEmpty.canApply(beforeInput: "三点开会。"))
    precondition(!undoToEmpty.canApply(beforeInput: "别的内容"))
}

do {
    var direct = LiveDraft()
    var box = "已有前缀："
    func sendDelegation(_ id: String, _ name: String, _ args: String, allowDelete: Bool = true) throws -> Event? {
        _ = try direct.receive(["type": "session.delegation.created", "delegation": ["id": id]])
        let item = ["type": "function_call", "call_id": "dc" + id, "name": name, "arguments": args]
        return try direct.receive(
            ["type": "response.event", "delegation_id": id,
             "event": ["type": "response.output_item.done", "item": item] as Event]
        ) { current, target in
            let patch = LiveTextPatch.diff(from: current, to: target)
            guard allowDelete || patch.removed.isEmpty else { return false }
            guard patch.canApply(beforeInput: box) else { return false }
            box.removeLast(patch.deleteCount)
            box.append(patch.inserted)
            return true
        }
    }

    _ = try sendDelegation("1", "append_text", #"{"text":"明天三点开会。"}"#)
    precondition(direct.text == "明天三点开会。" && box == "已有前缀：明天三点开会。")

    _ = try sendDelegation("2", "correct_text", #"{"original":"三点","text":"五点"}"#)
    precondition(direct.text == "明天五点开会。" && box == "已有前缀：明天五点开会。")

    // Simulate user moving cursor / editing host box so context no longer matches.
    box = "光标已移动"
    let rejected = try sendDelegation("3", "correct_text", #"{"original":"五点","text":"六点"}"#)
    precondition(direct.text == "明天五点开会。" && box == "光标已移动")
    precondition(direct.answer.contains("未能回改"))
    let outputJSON = ((rejected?["item"] as? Event)?["output"] as? String) ?? ""
    precondition(outputJSON.contains(#""ok":false"#))

    // Undo also respects commit verification.
    _ = try sendDelegation("4", "undo_edit", "{}")
    precondition(direct.text == "明天五点开会。" && box == "光标已移动")

    // Restoring matching suffix allows undo to succeed cleanly.
    box = "已有前缀：明天五点开会。"
    _ = try sendDelegation("5", "undo_edit", "{}")
    precondition(direct.text == "明天三点开会。" && box == "已有前缀：明天三点开会。")
}

print("Live settings, ending, and draft tests passed")
