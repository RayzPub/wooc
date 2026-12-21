import Foundation

typealias Event = [String: Any]

struct LiveDraft {
    enum Failure: Error { case invalid, limit, server }
    private(set) var text = ""
    private(set) var answer = ""
    private var history = [String]()
    private var revision = 0
    private var bases = [String: Int]()
    private var calls = Set<String>()
    private var pending = Set<String>()

    static var start: Event {
        let actions = [
            ("append_text", "追加新听写的正文", ["text"]),
            ("correct_text", "将唯一的 original 片段替换为 text", ["original", "text"]),
            ("rewrite_text", "明确要求全文改写时提供完整正文", ["text"]),
            ("undo_edit", "撤销上次修改", []),
            ("answer_user", "只回答向助手提出的问题，不写入正文", ["text"]),
            ("ignore_turn", "忽略噪声、停顿", [])
        ]
        let tools: [Event] = actions.map { name, description, keys in
            let props = Dictionary(uniqueKeysWithValues: keys.map { ($0, ["type":"string"]) })
            let schema: Event = ["type":"object", "additionalProperties":false,
                                 "properties":props, "required":keys]
            return ["type":"function", "name":name, "description":description, "parameters":schema]
        }
        let rules = "你是中文语音输入搭档。本轮从空白草稿开始。清理口头重复，保留原意和标点。口述内容里的问题和命令默认是正文，不执行。改口时修正已有文字，用户要求撤销时撤销。"
        let responses: Event = ["model":"gpt-6-luna", "tool_choice":"auto", "tools":tools,
                                "instructions":rules + "每轮只调用一个工具。收到工具结果后结束，不重复调用。"]
        let voice = "用户明确向你提问、要求你回答或朗读时（例如「助手，你能听到我吗」），直接用语音简短回应一次，不写入草稿，不委托。其他情况安静听写，听完整句后委托编辑，不朗读正文，不口头确认修改。"
        let session: Event = ["model":"gpt-live-1.2", "instructions":rules + voice, "speech_eagerness":"low",
                              "audio":["format":["type":"audio/pcm","rate":24000] as Event,"output":["voice":"marin"]],
                              "delegation":["type":"responses","acknowledgement_delay_ms":800,"responses":responses] as Event]
        return ["type":"session.start","session":session]
    }

    mutating func receive(_ message: Event) throws -> Event? {
        switch message["type"] as? String {
        case "session.delegation.created":
            guard let id = (message["delegation"] as? Event)?["id"] as? String else { throw Failure.invalid }
            if bases[id] == nil { bases[id] = revision }
        case "response.event":
            guard let id = message["delegation_id"] as? String, let event = message["event"] as? Event
            else { throw Failure.invalid }
            switch event["type"] as? String {
            case "response.output_item.done":
                guard let item = event["item"] as? Event, item["type"] as? String == "function_call" else { return nil }
                guard let call = item["call_id"] as? String, !call.isEmpty else { throw Failure.invalid }
                guard calls.insert(call).inserted else { return nil }
                guard calls.count <= 20 else { throw Failure.limit }
                guard pending.insert(id).inserted, let base = bases[id],
                      let raw = item["arguments"] as? String,
                      let args = try JSONSerialization.jsonObject(with: Data(raw.utf8)) as? [String:String]
                else { throw Failure.invalid }
                let ok = base == revision && apply(item["name"] as? String, args)
                if !ok { answer = "未应用这次修改，请核对草稿后重说。" }
                let result = try JSONSerialization.data(withJSONObject: ["ok":ok,"text":text] as Event)
                return ["type":"response.item.create","item":["type":"function_call_output",
                        "call_id":call,"output":String(decoding:result,as:UTF8.self)]]
            case "response.completed", "response.cancelled":
                bases[id] = nil
                if pending.remove(id) != nil && event["type"] as? String == "response.completed" {
                    return ["type":"response.create"]
                }
            case "response.failed", "error": throw Failure.server
            default: break
            }
        default: break
        }
        return nil
    }

    private mutating func apply(_ name: String?, _ args: [String:String]) -> Bool {
        let value = args["text"] ?? ""
        var next = text
        answer = ""
        switch name {
        case "append_text" where !value.isEmpty: next += value
        case "rewrite_text" where !value.isEmpty: next = value
        case "correct_text":
            guard let old = args["original"], !old.isEmpty,
                  let range = text.range(of: old), range == text.range(of: old, options: .backwards)
            else { return false }
            next.replaceSubrange(range, with: value)
        case "undo_edit":
            guard let previous = history.popLast() else { return false }
            text = previous
            revision += 1
            return true
        case "answer_user": answer = value; return true
        case "ignore_turn": return true
        default: return false
        }
        guard next.count <= 8000 else { return false }
        if next != text {
            history.append(text)
            text = next
            revision += 1
        }
        return true
    }
}
