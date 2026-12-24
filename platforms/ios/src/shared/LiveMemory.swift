import Foundation

struct TermEntry: Codable, Equatable {
    var term: String
    var aliases: [String]
    var note: String
    var category: String
    var pinned: Bool
    var hits: Int
    var lastUsed: Int64

    enum CodingKeys: String, CodingKey {
        case term, aliases, note, category, pinned, hits
        case lastUsed = "last_used"
    }

    init(
        term: String,
        aliases: [String] = [],
        note: String = "",
        category: String = "",
        pinned: Bool = false,
        hits: Int = 0,
        lastUsed: Int64 = 0
    ) {
        self.term = term
        self.aliases = aliases
        self.note = note
        self.category = category
        self.pinned = pinned
        self.hits = hits
        self.lastUsed = lastUsed
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        term = try c.decode(String.self, forKey: .term)
        aliases = try c.decodeIfPresent([String].self, forKey: .aliases) ?? []
        note = try c.decodeIfPresent(String.self, forKey: .note) ?? ""
        category = try c.decodeIfPresent(String.self, forKey: .category) ?? ""
        pinned = try c.decodeIfPresent(Bool.self, forKey: .pinned) ?? false
        hits = try c.decodeIfPresent(Int.self, forKey: .hits) ?? 0
        lastUsed = try c.decodeIfPresent(Int64.self, forKey: .lastUsed) ?? 0
    }
}

struct SnippetEntry: Codable, Equatable {
    var label: String
    var value: String
    var category: String
    var pinned: Bool
    var hits: Int
    var lastUsed: Int64

    enum CodingKeys: String, CodingKey {
        case label, value, category, pinned, hits
        case lastUsed = "last_used"
    }

    init(
        label: String,
        value: String,
        category: String = "",
        pinned: Bool = false,
        hits: Int = 0,
        lastUsed: Int64 = 0
    ) {
        self.label = label
        self.value = value
        self.category = category
        self.pinned = pinned
        self.hits = hits
        self.lastUsed = lastUsed
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        label = try c.decode(String.self, forKey: .label)
        value = try c.decode(String.self, forKey: .value)
        category = try c.decodeIfPresent(String.self, forKey: .category) ?? ""
        pinned = try c.decodeIfPresent(Bool.self, forKey: .pinned) ?? false
        hits = try c.decodeIfPresent(Int.self, forKey: .hits) ?? 0
        lastUsed = try c.decodeIfPresent(Int64.self, forKey: .lastUsed) ?? 0
    }
}

struct SnippetLookupResult: Equatable {
    let ok: Bool
    let changed: Bool
    let status: String
    let outputJSON: String
}

struct LiveMemory: Codable, Equatable {
    static let maxTerms = 300
    static let maxSnippets = 200
    static let maxTermChars = 80
    static let maxAliases = 8
    static let maxAliasChars = 40
    static let maxNoteChars = 80
    static let maxCategoryChars = 24
    static let maxLabelChars = 60
    static let maxValueChars = 500
    static let maxPromptChars = 2400
    static let hotTermsLimit = 40
    static let inlineSnippetsThreshold = 8
    static let inlineSnippetsMaxChars = 600
    static let managerInlineLimit = 30

    var terms: [TermEntry]
    var snippets: [SnippetEntry]

    init(terms: [TermEntry] = [], snippets: [SnippetEntry] = []) {
        self.terms = terms
        self.snippets = snippets
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        terms = try c.decodeIfPresent([TermEntry].self, forKey: .terms) ?? []
        snippets = try c.decodeIfPresent([SnippetEntry].self, forKey: .snippets) ?? []
    }

    var isEmpty: Bool { terms.isEmpty && snippets.isEmpty }

    var countSummary: String {
        let book = normalized()
        if book.isEmpty { return "暂无条目" }
        return "\(book.terms.count) 词条 · \(book.snippets.count) 信息"
    }

    static func nowUnix() -> Int64 {
        Int64(Date().timeIntervalSince1970)
    }

    static func cleanLine(_ raw: String, maxChars: Int) -> String {
        var out = ""
        var lastSpace = false
        for scalar in raw.unicodeScalars {
            if scalar == "\n" || scalar == "\r" || scalar == "\t"
                || scalar == "\u{2028}" || scalar == "\u{2029}" {
                if !lastSpace && !out.isEmpty {
                    out.append(" ")
                    lastSpace = true
                }
            } else if !CharacterSet.controlCharacters.contains(scalar) {
                if scalar == " " {
                    if !lastSpace && !out.isEmpty {
                        out.append(" ")
                        lastSpace = true
                    }
                } else {
                    out.unicodeScalars.append(scalar)
                    lastSpace = false
                }
            }
        }
        return String(out.trimmingCharacters(in: .whitespaces).prefix(maxChars))
    }

    static func cleanMultiline(_ raw: String, maxChars: Int) -> String {
        var out = ""
        var lastNL = false
        for scalar in raw.unicodeScalars {
            if scalar == "\r" { continue }
            if scalar == "\n" || scalar == "\u{2028}" || scalar == "\u{2029}" {
                if !lastNL && !out.isEmpty {
                    out.append("\n")
                    lastNL = true
                }
            } else if scalar == "\t" {
                out.append(" ")
                lastNL = false
            } else if !CharacterSet.controlCharacters.contains(scalar) {
                out.unicodeScalars.append(scalar)
                lastNL = false
            }
        }
        return String(out.trimmingCharacters(in: .whitespacesAndNewlines).prefix(maxChars))
    }

    private static func sameKey(_ a: String, _ b: String) -> Bool {
        a.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            == b.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    private static func categoryMatches(_ entryCat: String, preferred: [String]) -> Bool {
        guard !entryCat.isEmpty, !preferred.isEmpty else { return false }
        let low = entryCat.lowercased()
        return preferred.contains { p in
            let pLow = p.lowercased()
            return low == pLow || low.contains(pLow) || pLow.contains(low)
        }
    }

    private static func looksLikeAPIKey(_ value: String) -> Bool {
        let trimSet = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_")).inverted
        for token in value.components(separatedBy: .whitespacesAndNewlines) {
            let trimmed = token.trimmingCharacters(in: trimSet)
            if trimmed.hasPrefix("sk-"), trimmed.count >= 20 {
                let asciiSafe = trimmed.utf8.allSatisfy { b in
                    (48...57).contains(b) || (65...90).contains(b) || (97...122).contains(b)
                        || b == 45 || b == 95
                }
                if asciiSafe { return true }
            }
        }
        return false
    }

    static func parseAliases(_ raw: String, term: String) -> [String] {
        let separators = CharacterSet(charactersIn: ",，、/;；\n")
        var out = [String]()
        for part in raw.components(separatedBy: separators) {
            let cleaned = cleanLine(part, maxChars: maxAliasChars)
            if cleaned.isEmpty || sameKey(cleaned, term) { continue }
            if out.contains(where: { sameKey($0, cleaned) }) { continue }
            out.append(cleaned)
            if out.count >= maxAliases { break }
        }
        return out
    }

    func categories() -> [String] {
        var out = [String]()
        for cat in terms.map(\.category) + snippets.map(\.category) {
            let trimmed = cat.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty, !out.contains(where: { Self.sameKey($0, trimmed) }) {
                out.append(trimmed)
            }
        }
        return out
    }

    func normalized() -> LiveMemory {
        var nextTerms = [TermEntry]()
        for entry in terms {
            let term = Self.cleanLine(entry.term, maxChars: Self.maxTermChars)
            guard !term.isEmpty else { continue }
            let aliases = Self.parseAliases(entry.aliases.joined(separator: ","), term: term)
            let note = Self.cleanLine(entry.note, maxChars: Self.maxNoteChars)
            let category = Self.cleanLine(entry.category, maxChars: Self.maxCategoryChars)
            if let idx = nextTerms.firstIndex(where: { Self.sameKey($0.term, term) }) {
                nextTerms[idx] = TermEntry(
                    term: term,
                    aliases: aliases,
                    note: note,
                    category: category,
                    pinned: nextTerms[idx].pinned || entry.pinned,
                    hits: max(nextTerms[idx].hits, entry.hits),
                    lastUsed: max(nextTerms[idx].lastUsed, entry.lastUsed)
                )
            } else if nextTerms.count < Self.maxTerms {
                nextTerms.append(TermEntry(
                    term: term,
                    aliases: aliases,
                    note: note,
                    category: category,
                    pinned: entry.pinned,
                    hits: entry.hits,
                    lastUsed: entry.lastUsed
                ))
            }
        }

        var nextSnippets = [SnippetEntry]()
        for entry in snippets {
            let label = Self.cleanLine(entry.label, maxChars: Self.maxLabelChars)
            let value = Self.cleanMultiline(entry.value, maxChars: Self.maxValueChars)
            let category = Self.cleanLine(entry.category, maxChars: Self.maxCategoryChars)
            guard !label.isEmpty, !value.isEmpty, !Self.looksLikeAPIKey(value) else { continue }
            if let idx = nextSnippets.firstIndex(where: { Self.sameKey($0.label, label) }) {
                nextSnippets[idx] = SnippetEntry(
                    label: label,
                    value: value,
                    category: category,
                    pinned: nextSnippets[idx].pinned || entry.pinned,
                    hits: max(nextSnippets[idx].hits, entry.hits),
                    lastUsed: max(nextSnippets[idx].lastUsed, entry.lastUsed)
                )
            } else if nextSnippets.count < Self.maxSnippets {
                nextSnippets.append(SnippetEntry(
                    label: label,
                    value: value,
                    category: category,
                    pinned: entry.pinned,
                    hits: entry.hits,
                    lastUsed: entry.lastUsed
                ))
            }
        }

        return LiveMemory(terms: nextTerms, snippets: nextSnippets)
    }

    func sortedForDisplay() -> LiveMemory {
        var book = normalized()
        book.terms.sort {
            if $0.pinned != $1.pinned { return $0.pinned && !$1.pinned }
            if $0.hits != $1.hits { return $0.hits > $1.hits }
            return $0.lastUsed > $1.lastUsed
        }
        book.snippets.sort {
            if $0.pinned != $1.pinned { return $0.pinned && !$1.pinned }
            if $0.hits != $1.hits { return $0.hits > $1.hits }
            return $0.lastUsed > $1.lastUsed
        }
        return book
    }

    mutating func upsertTerm(
        _ rawTerm: String,
        aliases rawAliases: String,
        note rawNote: String,
        category rawCategory: String = ""
    ) -> Result<String, MemoryError> {
        let term = Self.cleanLine(rawTerm, maxChars: Self.maxTermChars)
        guard !term.isEmpty else { return .failure(.message("词条名称不能为空")) }
        let aliases = Self.parseAliases(rawAliases, term: term)
        let note = Self.cleanLine(rawNote, maxChars: Self.maxNoteChars)
        let category = Self.cleanLine(rawCategory, maxChars: Self.maxCategoryChars)
        let ts = Self.nowUnix()
        if let idx = terms.firstIndex(where: { Self.sameKey($0.term, term) }) {
            terms[idx].term = term
            terms[idx].aliases = aliases
            terms[idx].note = note
            if !category.isEmpty { terms[idx].category = category }
            terms[idx].lastUsed = ts
        } else {
            guard terms.count < Self.maxTerms else {
                return .failure(.message("专名词库已达上限，请先删除不需要的词条"))
            }
            terms.append(TermEntry(
                term: term,
                aliases: aliases,
                note: note,
                category: category,
                pinned: false,
                hits: 0,
                lastUsed: ts
            ))
        }
        return .success(Self.formatTermConfirm(term, aliases: aliases))
    }

    mutating func upsertSnippet(
        _ rawLabel: String,
        value rawValue: String,
        category rawCategory: String = ""
    ) -> Result<String, MemoryError> {
        let label = Self.cleanLine(rawLabel, maxChars: Self.maxLabelChars)
        let value = Self.cleanMultiline(rawValue, maxChars: Self.maxValueChars)
        let category = Self.cleanLine(rawCategory, maxChars: Self.maxCategoryChars)
        guard !label.isEmpty, !value.isEmpty else {
            return .failure(.message("常用信息的名称和内容不能为空"))
        }
        guard !Self.looksLikeAPIKey(value) else {
            return .failure(.message("为了安全，请勿在常用信息中保存 API Key"))
        }
        let ts = Self.nowUnix()
        if let idx = snippets.firstIndex(where: { Self.sameKey($0.label, label) }) {
            snippets[idx].label = label
            snippets[idx].value = value
            if !category.isEmpty { snippets[idx].category = category }
            snippets[idx].lastUsed = ts
        } else {
            guard snippets.count < Self.maxSnippets else {
                return .failure(.message("常用信息已达上限，请先删除不需要的条目"))
            }
            snippets.append(SnippetEntry(
                label: label,
                value: value,
                category: category,
                pinned: false,
                hits: 0,
                lastUsed: ts
            ))
        }
        return .success("已记住常用信息：\(label)")
    }

    mutating func pinItem(kind rawKind: String, name rawName: String, pinned: Bool) -> Result<String, MemoryError> {
        let kind = rawKind.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let name = Self.cleanLine(rawName, maxChars: Self.maxTermChars)
        guard !name.isEmpty else { return .failure(.message("请指出要置顶或取消置顶的名称")) }
        let tryTerm = kind.isEmpty || kind == "term" || kind == "any"
        let trySnippet = kind.isEmpty || kind == "snippet" || kind == "any"

        if tryTerm,
           let idx = terms.firstIndex(where: { entry in
               Self.sameKey(entry.term, name) || entry.aliases.contains(where: { Self.sameKey($0, name) })
           }) {
            terms[idx].pinned = pinned
            return .success("\(pinned ? "已置顶" : "已取消置顶")词条：\(terms[idx].term)")
        }
        if trySnippet,
           let idx = snippets.firstIndex(where: { Self.sameKey($0.label, name) }) {
            snippets[idx].pinned = pinned
            return .success("\(pinned ? "已置顶" : "已取消置顶")常用信息：\(snippets[idx].label)")
        }
        return .failure(.message("未找到对应条目，请确认名称"))
    }

    mutating func deleteItem(kind rawKind: String, name rawName: String) -> Result<String, MemoryError> {
        let kind = rawKind.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let name = Self.cleanLine(rawName, maxChars: Self.maxTermChars)
        guard !name.isEmpty else { return .failure(.message("请指出要删除的名称")) }

        let tryTerm = kind.isEmpty || kind == "term" || kind == "any"
        let trySnippet = kind.isEmpty || kind == "snippet" || kind == "any"

        if tryTerm,
           let idx = terms.firstIndex(where: { entry in
               Self.sameKey(entry.term, name) || entry.aliases.contains(where: { Self.sameKey($0, name) })
           }) {
            let removed = terms.remove(at: idx)
            return .success("已删除词条：\(removed.term)")
        }
        if trySnippet,
           let idx = snippets.firstIndex(where: { Self.sameKey($0.label, name) }) {
            let removed = snippets.remove(at: idx)
            return .success("已删除常用信息：\(removed.label)")
        }
        return .failure(.message("未找到对应条目，请确认名称"))
    }

    func search(query rawQuery: String, category rawCategory: String) -> String {
        let q = Self.cleanLine(rawQuery, maxChars: 60).lowercased()
        let cat = Self.cleanLine(rawCategory, maxChars: Self.maxCategoryChars).lowercased()
        let unusedOnly = q == "unused" || q == "未使用" || q == "没用过"
        let book = sortedForDisplay()

        var lines = [String]()
        for t in book.terms {
            if !cat.isEmpty && !t.category.lowercased().contains(cat) { continue }
            if unusedOnly {
                if t.hits != 0 || t.pinned { continue }
            } else if !q.isEmpty {
                let matched = t.term.lowercased().contains(q)
                    || t.note.lowercased().contains(q)
                    || t.category.lowercased().contains(q)
                    || t.aliases.contains(where: { $0.lowercased().contains(q) })
                if !matched { continue }
            }
            lines.append(Self.formatTermLine(t))
            if lines.count >= 20 { break }
        }
        var snippetCount = 0
        for s in book.snippets {
            if !cat.isEmpty && !s.category.lowercased().contains(cat) { continue }
            if unusedOnly {
                if s.hits != 0 || s.pinned { continue }
            } else if !q.isEmpty {
                let matched = s.label.lowercased().contains(q)
                    || s.value.lowercased().contains(q)
                    || s.category.lowercased().contains(q)
                if !matched { continue }
            }
            let compact = s.value.replacingOccurrences(of: "\n", with: " / ")
            lines.append("- [信息] \(s.label)：\(compact)")
            snippetCount += 1
            if snippetCount >= 15 { break }
        }
        return lines.isEmpty ? "没有找到匹配的词条或常用信息。" : lines.joined(separator: "\n")
    }

    @discardableResult
    mutating func recordUsage(fromText text: String, now ts: Int64 = LiveMemory.nowUnix()) -> Bool {
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, !terms.isEmpty else {
            return false
        }
        let lower = text.lowercased()
        var changed = false
        for i in terms.indices {
            let needle = terms[i].term.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            guard !needle.isEmpty else { continue }
            if lower.contains(needle) {
                terms[i].hits += 1
                terms[i].lastUsed = ts
                changed = true
            }
        }
        return changed
    }

    mutating func lookupSnippet(label rawLabel: String, now ts: Int64 = LiveMemory.nowUnix()) -> SnippetLookupResult {
        let query = Self.cleanLine(rawLabel, maxChars: Self.maxLabelChars)
        guard !query.isEmpty else {
            return SnippetLookupResult(
                ok: false,
                changed: false,
                status: "",
                outputJSON: Self.encodeJSON(["ok": false, "error": "请指定要查询的常用信息名称"])
            )
        }
        let qLow = query.lowercased()
        let exact = snippets.firstIndex(where: { Self.sameKey($0.label, query) })
        let idx = exact ?? {
            let matches = snippets.indices.filter {
                let l = snippets[$0].label.lowercased()
                return l.contains(qLow) || qLow.contains(l)
            }
            return matches.count == 1 ? matches[0] : nil
        }()

        if let i = idx {
            snippets[i].hits += 1
            snippets[i].lastUsed = ts
            let label = snippets[i].label
            let value = snippets[i].value
            return SnippetLookupResult(
                ok: true,
                changed: true,
                status: "已读取常用信息：\(label)",
                outputJSON: Self.encodeJSON(["ok": true, "label": label, "value": value])
            )
        }
        let available = Array(snippets.prefix(30).map(\.label))
        return SnippetLookupResult(
            ok: false,
            changed: false,
            status: "",
            outputJSON: Self.encodeJSON([
                "ok": false,
                "error": "未找到匹配的常用信息",
                "available": available
            ])
        )
    }

    func shouldInlineSnippets() -> Bool {
        guard snippets.count <= Self.inlineSnippetsThreshold else { return false }
        let totalChars = snippets.reduce(0) { $0 + $1.label.count + $1.value.count }
        return totalChars <= Self.inlineSnippetsMaxChars
    }

    func dictationContext(preferredCategories: [String] = []) -> String {
        let book = normalized()
        guard !book.isEmpty else { return "" }

        let rankedTerms = book.terms.sorted { a, b in
            if a.pinned != b.pinned { return a.pinned && !b.pinned }
            let aCtx = Self.categoryMatches(a.category, preferred: preferredCategories)
            let bCtx = Self.categoryMatches(b.category, preferred: preferredCategories)
            if aCtx != bCtx { return aCtx && !bCtx }
            if a.hits != b.hits { return a.hits > b.hits }
            return a.lastUsed > b.lastUsed
        }

        var out = "\n【个人词库与常用信息】"
        if !rankedTerms.isEmpty {
            out += "\n专名与易错纠偏（遇到同音、近音或英文的中文谐音误听，即使未列出全部别名，凡符合语境一律优先按下列标准拼写与大小写输出）："
            for entry in rankedTerms.prefix(Self.hotTermsLimit) {
                let line = Self.formatTermLine(entry)
                if out.count + line.count + 1 > Self.maxPromptChars { break }
                out += "\n" + line
            }
        }
        if !book.snippets.isEmpty {
            let rankedSnippets = book.snippets.sorted { a, b in
                if a.pinned != b.pinned { return a.pinned && !b.pinned }
                let aCtx = Self.categoryMatches(a.category, preferred: preferredCategories)
                let bCtx = Self.categoryMatches(b.category, preferred: preferredCategories)
                if aCtx != bCtx { return aCtx && !bCtx }
                if a.hits != b.hits { return a.hits > b.hits }
                return a.lastUsed > b.lastUsed
            }
            if book.shouldInlineSnippets() {
                let header = "\n常用信息（仅当用户明确要求插入、填写或询问时才使用，严禁主动编造、擅自插入或泄露）："
                if out.count + header.count < Self.maxPromptChars {
                    out += header
                    for entry in rankedSnippets {
                        let compact = entry.value.replacingOccurrences(of: "\n", with: " / ")
                        let line = "- \(entry.label)：\(compact)"
                        if out.count + line.count + 1 > Self.maxPromptChars { break }
                        out += "\n" + line
                    }
                }
            } else {
                let header = "\n常用信息目录（仅当用户明确要求插入、填写或询问某项时，先调用 lookup_snippet(label) 查询准确内容再写入，严禁编造或擅自泄露）：\n"
                if out.count + header.count < Self.maxPromptChars {
                    out += header
                    var first = true
                    for entry in rankedSnippets {
                        let piece = first ? entry.label : "、\(entry.label)"
                        if out.count + piece.count > Self.maxPromptChars { break }
                        out += piece
                        first = false
                    }
                }
            }
        }
        return out
    }

    func managerSnapshot() -> String {
        let book = sortedForDisplay()
        guard !book.isEmpty else { return "（当前为空）" }
        let total = book.terms.count + book.snippets.count
        var lines = [String]()
        if total > Self.managerInlineLimit {
            let cats = book.categories()
            let catStr = cats.isEmpty ? "未分类" : cats.joined(separator: "、")
            lines.append("总计 \(book.terms.count) 条专名、\(book.snippets.count) 条常用信息（分类：\(catStr)）。以下仅列出置顶及高频前 20 条，查找其余条目请调用 search_memory：")
        }
        let termLimit = total > Self.managerInlineLimit ? 14 : book.terms.count
        let snippetLimit = total > Self.managerInlineLimit ? 8 : book.snippets.count
        if !book.terms.isEmpty {
            lines.append("专名与易错纠偏：")
            for entry in book.terms.prefix(termLimit) {
                lines.append(Self.formatTermLine(entry))
            }
        }
        if !book.snippets.isEmpty {
            lines.append("常用信息：")
            for entry in book.snippets.prefix(snippetLimit) {
                let compact = entry.value.replacingOccurrences(of: "\n", with: " / ")
                var prefix = ""
                if entry.pinned { prefix += "★ " }
                if !entry.category.isEmpty { prefix += "[\(entry.category)] " }
                lines.append("- \(prefix)\(entry.label)：\(compact)")
            }
        }
        let joined = lines.joined(separator: "\n")
        if joined.count > Self.maxPromptChars {
            return String(joined.prefix(Self.maxPromptChars)) + "\n…（更多条目请调用 search_memory）"
        }
        return joined
    }

    static func formatTermConfirm(_ term: String, aliases: [String]) -> String {
        if aliases.isEmpty {
            return "已记住词条：\(term)"
        }
        return "已记住：\(term)（易错：\(aliases.joined(separator: "、"))）"
    }

    static func formatTermLine(_ entry: TermEntry) -> String {
        var extras = [String]()
        if !entry.aliases.isEmpty {
            extras.append("易错：\(entry.aliases.joined(separator: "、"))")
        }
        if !entry.note.isEmpty {
            extras.append(entry.note)
        }
        var prefix = ""
        if entry.pinned { prefix += "★ " }
        if !entry.category.isEmpty { prefix += "[\(entry.category)] " }
        if extras.isEmpty {
            return "- \(prefix)\(entry.term)"
        }
        return "- \(prefix)\(entry.term)（\(extras.joined(separator: "；"))）"
    }

    private static func encodeJSON(_ payload: [String: Any]) -> String {
        if let data = try? JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys]) {
            return String(decoding: data, as: UTF8.self)
        }
        return #"{"ok":false}"#
    }

    mutating func applyTool(
        name: String,
        rawArgs: String,
        clipboard: () -> String?
    ) -> MemoryToolOutcome {
        guard let data = rawArgs.data(using: .utf8),
              let args = try? JSONSerialization.jsonObject(with: data) as? [String: String] else {
            return makeOutcome(ok: false, changed: false, status: "工具参数无效", error: "参数格式无效", results: nil)
        }
        switch name {
        case "upsert_term":
            switch upsertTerm(
                args["term"] ?? "",
                aliases: args["aliases"] ?? "",
                note: args["note"] ?? "",
                category: args["category"] ?? ""
            ) {
            case .success(let msg):
                return makeOutcome(ok: true, changed: true, status: msg, error: nil, results: nil)
            case .failure(let err):
                return makeOutcome(ok: false, changed: false, status: err.text, error: err.text, results: nil)
            }
        case "upsert_snippet":
            switch upsertSnippet(
                args["label"] ?? "",
                value: args["value"] ?? "",
                category: args["category"] ?? ""
            ) {
            case .success(let msg):
                return makeOutcome(ok: true, changed: true, status: msg, error: nil, results: nil)
            case .failure(let err):
                return makeOutcome(ok: false, changed: false, status: err.text, error: err.text, results: nil)
            }
        case "save_clipboard":
            let label = args["label"] ?? ""
            let kind = (args["kind"] ?? "snippet").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let category = args["category"] ?? ""
            guard let clip = clipboard(), !clip.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                let msg = "剪贴板里没有可用文字"
                return makeOutcome(ok: false, changed: false, status: msg, error: msg, results: nil)
            }
            let res: Result<String, MemoryError> = kind == "term"
                ? upsertTerm(clip, aliases: "", note: label, category: category)
                : upsertSnippet(label, value: clip, category: category)
            switch res {
            case .success(let msg):
                return makeOutcome(ok: true, changed: true, status: msg, error: nil, results: nil)
            case .failure(let err):
                return makeOutcome(ok: false, changed: false, status: err.text, error: err.text, results: nil)
            }
        case "pin_item":
            let kind = args["kind"] ?? "any"
            let target = args["name"] ?? ""
            let rawPin = (args["pinned"] ?? "true").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let pinned = !["false", "0", "no", "off"].contains(rawPin)
            switch pinItem(kind: kind, name: target, pinned: pinned) {
            case .success(let msg):
                return makeOutcome(ok: true, changed: true, status: msg, error: nil, results: nil)
            case .failure(let err):
                return makeOutcome(ok: false, changed: false, status: err.text, error: err.text, results: nil)
            }
        case "search_memory":
            let found = search(query: args["query"] ?? "", category: args["category"] ?? "")
            return makeOutcome(ok: true, changed: false, status: "已查询词库", error: nil, results: found)
        case "delete_item":
            switch deleteItem(kind: args["kind"] ?? "", name: args["name"] ?? "") {
            case .success(let msg):
                return makeOutcome(ok: true, changed: true, status: msg, error: nil, results: nil)
            case .failure(let err):
                return makeOutcome(ok: false, changed: false, status: err.text, error: err.text, results: nil)
            }
        case "answer_user":
            let text = Self.cleanLine(args["text"] ?? "", maxChars: 80)
            guard !text.isEmpty else {
                let msg = "回答不能为空"
                return makeOutcome(ok: false, changed: false, status: msg, error: msg, results: nil)
            }
            return makeOutcome(ok: true, changed: false, status: text, error: nil, results: nil)
        case "ignore_turn":
            return makeOutcome(ok: true, changed: false, status: "", error: nil, results: nil)
        default:
            return makeOutcome(ok: false, changed: false, status: "不支持的操作", error: "未知工具", results: nil)
        }
    }

    private func makeOutcome(
        ok: Bool,
        changed: Bool,
        status: String,
        error: String?,
        results: String?
    ) -> MemoryToolOutcome {
        var payload: [String: Any] = ["ok": ok]
        if let error { payload["error"] = error }
        if !status.isEmpty { payload["summary"] = status }
        if let results { payload["results"] = results }
        if changed || !ok { payload["memory"] = managerSnapshot() }
        return MemoryToolOutcome(
            ok: ok,
            changed: changed,
            status: status,
            outputJSON: Self.encodeJSON(payload)
        )
    }

    private static let voiceInstructions = "你是 wooc 的个人词库与常用信息语音管家。用户在专门的管理界面里通过语音新增、修改、纠偏、查询或删除专有名词与常用信息。用户每说完一句明确诉求并停顿后，必须立即委托后端工具处理，不要只是口头答应而不调用工具。不要寒暄或冗长复述；若允许语音回复，仅在完成或答复时简短确认一句话。严禁保存密码、银行卡号、验证码或 API Key，遇到此类请求时提醒用户不要保存。"

    private static let editorRules = """
你是 wooc 的个人词库与常用信息管理助手。依据下方「当前已保存的词库与常用信息」和用户的最新原话，调用合适的工具完成管理。
可用工具：
- upsert_term(term, aliases, note, category)：保存或更新专有名词与易错纠偏词条。term 填标准写法（如 "Tailscale"、"Wooc"、"设置"）；aliases 用逗号分隔常见误听或别名（如 "色纸,设制"，没有则填 ""）；note 填简短说明（没有则填 ""）；category 填简短分类标签（如 "开发"、"工作"、"生活"、"项目"，不确定可填 ""）。更新已有词条时保留用户未要求删除的已有别名和说明。
- upsert_snippet(label, value, category)：保存或更新常用信息片段（如邮箱、收货地址、常用链接、个人简介）。label 填简短名称，value 填准确内容，category 填简短分类标签（可留空）。严禁保存密码、银行卡号、验证码或 API Key；若用户要求保存此类敏感凭据，用 answer_user 拒绝并提醒。
- save_clipboard(label, kind, category)：当用户明确说“把剪贴板存成/保存为……”时调用。kind 填 "snippet"（常用信息，默认）或 "term"（专名），label 填名称（如“个人邮箱”或说明），category 填简短分类（可留空）。
- pin_item(kind, name, pinned)：置顶或取消置顶词条/常用信息（置顶条目会在每次听写时优先注入热词层）。kind 填 "term"、"snippet" 或 "any"，name 填对应名称，pinned 填 "true" 或 "false"。
- search_memory(query, category)：按关键词或分类查询全部已保存的词条与常用信息；查长期未使用的条目可传 query="unused"。当下方只显示摘要，或用户询问某类/某个历史条目时，先调用本工具检索再回答或修改/删除。
- delete_item(kind, name)：删除已有条目。kind 填 "term"、"snippet" 或 "any"，name 填对应词条或名称。
- answer_user(text)：回答用户查询（如播报已存条目）或简短提示，最多 80 字。
- ignore_turn()：忽略纯停顿、无意义填充音或环境噪声。
操作原则：
1. 专有名词、人名、项目名、同音误听纠偏（如“记住 Tailscale 和 Wooc”）使用 upsert_term 并主动归类（如“开发”）；具体值（邮箱、地址、链接、固定文案）使用 upsert_snippet。
2. 看到工具结果（function_call_output）后如所有用户诉求已完成，必须立即停止，不要重复调用或空转；若刚调用了 search_memory，请依据检索结果继续完成用户的修改、删除或 answer_user 回答。
3. 用户在同一句话中提到多个条目（例如“记住 Tailscale 和 Wooc”）时，可以连续调用多次工具分别保存。
4. 切勿编造用户没说过的内容；若名称或内容不明确，用 answer_user 简短追问。
"""

    static func startManagerEvent(for settings: LiveSettings, memory: LiveMemory) -> [String: Any] {
        let cfg = settings.normalized()
        let actions: [(String, String, [String])] = [
            ("upsert_term", "新增或更新专有名词与易错纠偏词条；aliases 用逗号分隔常见误听词（可留空），note 填简短说明（可留空），category 填简短分类如开发/工作/生活（可留空）", ["term", "aliases", "note", "category"]),
            ("upsert_snippet", "新增或更新一条常用信息片段（如邮箱、地址、链接）；category 填简短分类（可留空）；禁止保存密码、密钥或验证码", ["label", "value", "category"]),
            ("save_clipboard", "将当前系统剪贴板中的文本保存为常用信息（kind=snippet）或专名（kind=term），category 可留空", ["label", "kind", "category"]),
            ("pin_item", "置顶或取消置顶词条/常用信息；kind 为 term/snippet/any，pinned 为 true 或 false", ["kind", "name", "pinned"]),
            ("search_memory", "按关键词或分类检索已保存的词条与常用信息；query 填关键词（查未使用填 unused，可留空），category 填分类名（可留空）", ["query", "category"]),
            ("delete_item", "删除已保存的词条或常用信息；kind 为 term、snippet 或 any，name 为对应名称", ["kind", "name"]),
            ("answer_user", "回答用户查询或简短提示，不修改词库，最多80字", ["text"]),
            ("ignore_turn", "忽略停顿、口水词或环境噪声", [])
        ]
        let tools: [[String: Any]] = actions.map { name, description, keys in
            let props = Dictionary(uniqueKeysWithValues: keys.map { ($0, ["type": "string"]) })
            let schema: [String: Any] = [
                "type": "object",
                "additionalProperties": false,
                "properties": props,
                "required": keys
            ]
            return ["type": "function", "name": name, "description": description, "parameters": schema]
        }
        let snapshot = memory.managerSnapshot()
        let replies = cfg.playReplies
            ? "完成增删改或回答查询时，可以简短语音确认一句（20字以内），不要啰嗦或重复播报。"
            : "保持静默，不要发出语音，由后端工具结果或 answer_user 在界面文字反馈即可。"
        var responses: [String: Any] = [
            "model": cfg.editor,
            "tool_choice": "auto",
            "tools": tools,
            "instructions": "\(editorRules)\n\n当前已保存的词库与常用信息：\n\(snapshot)"
        ]
        if let effort = cfg.editorReasoningEffort {
            responses["reasoning"] = ["effort": effort]
        }
        let session: [String: Any] = [
            "model": cfg.model,
            "speech_eagerness": SpeechEagerness.high.rawValue,
            "instructions": "\(voiceInstructions)\(replies)\n当前已保存的词库与常用信息：\n\(snapshot)",
            "audio": [
                "format": ["type": "audio/pcm", "rate": 24000] as [String: Any],
                "output": ["voice": "marin"]
            ] as [String: Any],
            "delegation": [
                "type": "responses",
                "acknowledgement_delay_ms": 0,
                "responses": responses
            ] as [String: Any]
        ]
        return ["type": "session.start", "session": session]
    }
}

struct MemoryError: Error, Equatable {
    let text: String
    static func message(_ text: String) -> MemoryError { MemoryError(text: text) }
}

struct MemoryToolOutcome: Equatable {
    let ok: Bool
    let changed: Bool
    let status: String
    let outputJSON: String
}

struct LiveMemoryDriver {
    enum Failure: Error { case invalid, limit, server, saveFailed }

    private(set) var book: LiveMemory
    private(set) var status = ""
    private(set) var streamingPreview = ""
    private var activeDelegations = Set<String>()
    private var calls = Set<String>()
    private var pending = Set<String>()
    private var streamingItems = [String: (name: String, args: String)]()

    var hasPendingDelegations: Bool { !activeDelegations.isEmpty }

    init(book: LiveMemory) {
        self.book = book.normalized()
    }

    mutating func receive(
        _ message: [String: Any],
        finishing: Bool = false,
        clipboard: () -> String? = { nil },
        save: (LiveMemory) -> Bool = { _ in true },
        onChanged: (LiveMemory) -> Void = { _ in },
        log: (String) -> Void = { _ in }
    ) throws -> [String: Any]? {
        switch message["type"] as? String {
        case "session.delegation.created":
            guard let id = (message["delegation"] as? [String: Any])?["id"] as? String else {
                throw Failure.invalid
            }
            activeDelegations.insert(id)
            log("memory.delegation.created id=\(id)")
        case "response.event":
            guard let id = message["delegation_id"] as? String,
                  let event = message["event"] as? [String: Any] else {
                throw Failure.invalid
            }
            let etype = event["type"] as? String ?? ""
            switch etype {
            case "response.output_item.added":
                if let item = event["item"] as? [String: Any],
                   item["type"] as? String == "function_call",
                   let itemID = item["id"] as? String,
                   let name = item["name"] as? String {
                    streamingItems[itemID] = (name: name, args: "")
                }
            case "response.function_call_arguments.delta":
                if let itemID = event["item_id"] as? String,
                   let delta = event["delta"] as? String,
                   var entry = streamingItems[itemID] {
                    entry.args += delta
                    streamingItems[itemID] = entry
                    if entry.name == "upsert_term" || entry.name == "upsert_snippet" {
                        let key = entry.name == "upsert_term" ? "term" : "label"
                        if let partial = LiveDraft.extractPartialJSONString(from: entry.args, key: key) {
                            streamingPreview = partial
                        }
                    }
                }
            case "response.output_item.done":
                guard let item = event["item"] as? [String: Any],
                      item["type"] as? String == "function_call" else {
                    return nil
                }
                if let itemID = item["id"] as? String {
                    streamingItems[itemID] = nil
                }
                streamingPreview = ""
                guard let call = item["call_id"] as? String, !call.isEmpty else {
                    throw Failure.invalid
                }
                guard calls.insert(call).inserted else { return nil }
                guard calls.count <= 20 else { throw Failure.limit }

                let fnName = item["name"] as? String ?? ""
                let rawArgs = item["arguments"] as? String ?? ""
                let outcome = book.applyTool(name: fnName, rawArgs: rawArgs, clipboard: clipboard)
                if outcome.changed {
                    guard save(book) else { throw Failure.saveFailed }
                    onChanged(book)
                }
                if !outcome.status.isEmpty {
                    status = outcome.status
                }
                log("memory.apply name=\(fnName) ok=\(outcome.ok) changed=\(outcome.changed) status=\(outcome.status)")
                if finishing && fnName != "search_memory" {
                    return nil
                }
                pending.insert(id)
                return [
                    "type": "response.item.create",
                    "item": [
                        "type": "function_call_output",
                        "call_id": call,
                        "output": outcome.outputJSON
                    ] as [String: Any]
                ]
            case "response.completed", "response.cancelled":
                let hadPending = pending.remove(id) != nil
                if hadPending && etype == "response.completed" {
                    streamingItems.removeAll()
                    streamingPreview = ""
                    return ["type": "response.create"]
                }
                activeDelegations.remove(id)
                streamingItems.removeAll()
                streamingPreview = ""
            case "response.failed", "error":
                streamingItems.removeAll()
                streamingPreview = ""
                throw Failure.server
            default:
                break
            }
        default:
            break
        }
        return nil
    }
}
