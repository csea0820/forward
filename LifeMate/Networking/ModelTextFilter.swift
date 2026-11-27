import Foundation

/// 模型在正文末尾附的那段 ```json。字段全是可选——
/// 模型经常只写一半，缺的部分由界面补，不能因为少个 id 就整张卡丢掉。
struct DraftProposal: Decodable, Sendable {
    enum Kind: String, Decodable, Sendable {
        case action, recovery, goal, plan, reflection, memory
    }

    let kind: Kind?
    let title: String?
    let goalTitle: String?
    let durationMinutes: Int?
    let note: String?

    private let goalID: String?
    private let taskID: String?

    var goalIDValue: UUID? { goalID.flatMap(UUID.init(uuidString:)) }
    var taskIDValue: UUID? { taskID.flatMap(UUID.init(uuidString:)) }

    /// 解析不出 title 时这里给 nil，调用方直接不产卡。
    var titleValue: String? { title?.nilIfBlank }


    enum CodingKeys: String, CodingKey {
        case kind, title, note
        case goalTitle = "goal_title"
        case goalID = "goal_id"
        case taskID = "task_id"
        case durationMinutes = "duration_minutes"
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        kind = try c.decodeIfPresent(Kind.self, forKey: .kind)
        title = try c.decodeIfPresent(String.self, forKey: .title)
        goalTitle = try c.decodeIfPresent(String.self, forKey: .goalTitle)
        goalID = try c.decodeIfPresent(String.self, forKey: .goalID)
        taskID = try c.decodeIfPresent(String.self, forKey: .taskID)
        durationMinutes = Self.readInt(c, forKey: .durationMinutes)
        note = try c.decodeIfPresent(String.self, forKey: .note)
    }

    /// 有的模型把数字写成 "15"。这里两种都吃。
    private static func readInt(_ c: KeyedDecodingContainer<CodingKeys>,
                                forKey key: CodingKeys) -> Int? {
        if let i = try? c.decodeIfPresent(Int.self, forKey: key) { return i }
        guard let s = try? c.decodeIfPresent(String.self, forKey: key) else { return nil }
        return Int(s.trimmingCharacters(in: .whitespacesAndNewlines))
    }
}

extension DraftProposal.Kind {
    var kindValue: DraftKind {
        switch self {
        case .action: return .actionDraft
        case .recovery: return .recoveryDraft
        case .goal: return .goalDraft
        case .plan: return .planDraft
        case .reflection: return .reflectionDraft
        case .memory: return .memoryDraft
        }
    }
}

/// 流式文本过滤器：把正文原样吐给界面，同时把结尾的 ```json 段扣下来不显示。
///
/// 难点在于分隔符会跨 chunk 到达——正文里出现 "``" 而后一个 "`" 在下一片，
/// 此时不能把 "``" 冲出去，否则用户会看到半个代码块。
/// 所以每次只冲刷「确定不可能是分隔符前缀」的部分，其余留在手里。
final class ModelTextFilter: @unchecked Sendable {

    private static let fence = "```"
    private let lock = NSLock()

    private var held = ""
    private var inFence = false
    private var json = ""
    private var shown = ""

    /// 已展示给用户的正文（不含草案 JSON）。存进多轮上下文时用它。
    var visibleText: String { lock.lmWithLock { shown } }
    var jsonBlock: String? {
        lock.lmWithLock { json.trimmed.isEmpty ? nil : json.trimmed }
    }

    /// 喂进一片，返回此刻可以安全展示的部分。
    func consume(_ piece: String) -> String {
        lock.lmWithLock {
            held += piece
            return inFence ? drainFence() : flushText()
        }
    }

    /// 流结束后调用：手里剩的如果不是半个分隔符，就是正文，冲出去。
    func finish() -> String {
        lock.lmWithLock {
            defer { held = "" }
            return inFence ? "" : held
        }
    }

    // 只能在持锁路径里调用。

    private func flushText() -> String {
        guard let range = held.range(of: Self.fence) else {
            let keep = held.suffix(Self.fence.count - 1).prefix { $0 == "`" }
            let cut = held.index(held.endIndex, offsetBy: keep.count)
            let out = String(held[..<cut])
            held = String(held[cut...])
            shown += out
            return out
        }
        let out = String(held[..<range.lowerBound])
        held = String(held[range.upperBound...])
        inFence = true
        _ = skipToJsonLang()
        let visible = out
        shown += visible
        return visible
    }

    /// 吃掉 "json" / "JSON" 这类语言标记，直到行尾。
    private func skipToJsonLang() -> Bool {
        guard let newline = held.firstIndex(of: "\n") else { return false }
        let lang = String(held[..<newline]).trimmed
        held = String(held[held.index(after: newline)...])
        return lang.isEmpty || lang.lowercased() == "json"
    }

    private func drainFence() -> String {
        if held.isEmpty { return "" }
        if let range = held.range(of: Self.fence) {
            json += String(held[..<range.lowerBound])
            held = ""
            inFence = false
            return ""
        }
        // 结尾可能是半个闭合分隔符，先扣着。
        let keep = held.suffix(Self.fence.count - 1).prefix { $0 == "`" }
        let cut = held.index(held.endIndex, offsetBy: keep.count)
        json += String(held[..<cut])
        held = String(held[cut...])
        return ""
    }
}
