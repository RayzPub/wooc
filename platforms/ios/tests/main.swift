// Run with swiftc src/app/LiveDraft.swift tests/main.swift -o /tmp/wooc-live-test && /tmp/wooc-live-test
import Foundation

var draft = LiveDraft()
let start = try JSONSerialization.data(withJSONObject: LiveDraft.start)
precondition(!start.isEmpty)
func begin(_ id: String) throws {
    _ = try draft.receive(["type":"session.delegation.created", "delegation":["id":id]])
}
func call(_ id: String, _ name: String, _ args: String) throws -> Event? {
    let item = ["type":"function_call", "call_id":"c" + id, "name":name, "arguments":args]
    return try draft.receive(["type":"response.event","delegation_id":id,
        "event":["type":"response.output_item.done","item":item] as Event])
}
try begin("1")
try begin("stale")
let first = try call("1","append_text",#"{"text":"三点开会"}"#)
precondition(first?["type"] as? String == "response.item.create")
let duplicate = try call("1","append_text",#"{"text":"三点开会"}"#)
precondition(duplicate == nil)
let done = try draft.receive(["type":"response.event","delegation_id":"1","event":["type":"response.completed"]])
precondition(done?["type"] as? String == "response.create")
_ = try call("stale","rewrite_text",#"{"text":"错误版本"}"#)
precondition(draft.text == "三点开会")
try begin("2")
_ = try call("2","correct_text",#"{"original":"三","text":"五"}"#)
precondition(draft.text == "五点开会")
try begin("3")
_ = try call("3","undo_edit","{}")
precondition(draft.text == "三点开会")
try begin("4")
_ = try call("4","rewrite_text",#"{"text":"谢谢，谢谢"}"#)
try begin("5")
_ = try call("5","correct_text",#"{"original":"谢谢","text":"多谢"}"#)
precondition(draft.text == "谢谢，谢谢")
try begin("6")
_ = try call("6","answer_user",#"{"text":"收到"}"#)
precondition(draft.answer == "收到" && draft.text == "谢谢，谢谢")
print("Live draft tests passed")
