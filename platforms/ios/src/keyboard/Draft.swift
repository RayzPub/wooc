#if DEBUG && WOOC_DEMO
struct Draft {
    static let sample = "明天下午三点开会。"
    static let revision = "请大家明天下午五点准时参加会议，谢谢！"
    private var history: [String] = []
    var text: String { history.last ?? "" }
    mutating func insert() { history = [Self.sample] }
    mutating func append(_ text: String) { history.append(self.text + text) }
    mutating func revise() {
        if text == Self.sample { history.append(Self.revision) }
    }
    mutating func undo() { _ = history.popLast() }
    mutating func reset() { history.removeAll() }
}
#endif
