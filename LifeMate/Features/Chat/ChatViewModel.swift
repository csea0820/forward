import Foundation
import Observation
import LifeMateKit

// 对话页状态容器。对应原型 `#chat` 区段：
//   · 视图树 1514–1540 行（D1–D18 + 浮层 E1–E6）
//   · 数据契约 1658–1692 行（POST /v1/chat SSE · drafts/{id}/commit）
//   · 页面状态矩阵 1693–1704 行
//   · 意图 × 写入矩阵 1641–1651 行（本页最高风险表）
//
// 三条硬约束在本文件里一处收口：
//   1. 写库只有 `confirm(draftID:)` 一个入口，且只被 E2 的「确认」按钮调用；
//      模型给的 tool_call 永远停在 `DraftCardDTO`（草案态），客户端不产生任何业务写调用。
//   2. 卡片上「将要写入什么」只用服务端下发的 `write_preview` / `DraftFieldDTO`，
//      客户端不拼文案（原型 1737 行的 warn）。
//   3. 不调 `DisplayStatusRule`、不比较 due_at、不推断逾期。409/410 一律按
//      页面状态矩阵回落成卡片态，不静默失败。

// MARK: - 页面态（原型 #chat 的 5 个 sview）

/// chat-a…chat-e 四类高频意图 + 一条追溯链。
/// 运行时消息流由 SSE 驱动；`seed` 只为 `#Preview` 与验收对照提供原型逐字文案。
enum ChatScene: String, CaseIterable, Identifiable {
    case createGoal        // chat-a 创建目标 · D4 / D8 / D5
    case recordAction      // chat-b 记录行动 · D6 / D7 / D11 / D14
    case adjustPlan        // chat-c 调整计划 · D15 / D10
    case resumeRecovery    // chat-d 恢复中断 · D16 / D13 / D5 / D17
    case traceContext      // chat-e 上下文追溯 · D12 / D11 / D14 / D18

    var id: String { rawValue }

    /// 原型标签页文案。
    var title: String {
        switch self {
        case .createGoal: return "创建目标"
        case .recordAction: return "记录行动"
        case .adjustPlan: return "调整计划"
        case .resumeRecovery: return "恢复中断"
        case .traceContext: return "上下文追溯"
        }
    }
}

// MARK: - 消息模型
//
// 原型实现要点 1708 行：MessagePart 用稳定 id，delta 只追加文本 part，
// 绝不重建卡片视图（否则每帧都触发卡片动画）。

enum ChatRole: String, Sendable {
    case user
    case assistant
}

/// D17 用户消息送达态。`failed` 用灰色边框 + 「未送达 · 重试」，不用红色感叹号。
enum ChatDelivery: Sendable, Equatable {
    case sending
    case sent
    case failed(String, canRetry: Bool)
}

/// 一段 AI 文本（D3）。`interrupted` 为打断后保留内容并标注「已中断」（D18）。
struct ChatTextPart {
    let id: UUID
    var text: String
    /// D18 打断后保留内容并标注。
    var interrupted: Bool = false
}

/// D6 归属确认：独立的候选 chips 消息，绝不与 D7 卡片合并（原型 1576 行）。
/// 候选只来自 `fields[].candidates`，客户端不做相似度猜测。
struct ChatAttributionPart {
    let id: UUID
    var fieldKey: String
    var candidates: [DraftFieldDTO.Candidate]
    var selectedID: UUID?
    /// 「不属于任何目标」是合法出口（原型 1575 行）。
    var allowsUnrelated: Bool
}

/// D8 内联 chips：点击等于发一句话，走同一条意图识别链路，不是快捷键。
struct ChatReplyChipsPart {
    let id: UUID
    var options: [String]
}

/// D4 / D7 / D10 / D13 草案卡。`edits` 是 E1 的本地改动，保存后仍需 E2。
struct ChatDraftPart {
    let id: UUID
    var draft: DraftCardDTO
    var shownAt: Date
    /// 键存在即被用户改过；值为 nil = 「还不确定」→ 该字段存 NULL，不随行发送。
    var edits: [String: DraftValue?] = [:]
    var state: ChatDraftState = .open
    /// 410 已经提示过一次「重新确认」，第二次直接降级为已跳过。
    var expiredNotified = false

    /// 发给 commit 的字段：服务端原值 + 用户改动，NULL 字段整键省略。
    var outgoingFields: [String: DraftValue] {
        var out: [String: DraftValue] = [:]
        for field in draft.fields {
            if let edit = edits[field.key] {
                if let value = edit { out[field.key] = value }
            } else if let value = field.value {
                out[field.key] = value
            }
        }
        return out
    }

    /// E1 之后的展示值：只改显示口径，不改变要写入的内容来源。
    func displayValue(of field: DraftFieldDTO) -> DraftValue? {
        if let edit = edits[field.key] { return edit ?? nil }
        return field.value
    }

    var hasEdits: Bool { !edits.isEmpty }
}

/// 草案卡生命周期，逐条对应页面状态矩阵（1695–1704 行）与 D5（1569–1570 行）。
enum ChatDraftState: Sendable, Equatable {
    /// 待确认，卡片可操作
    case open
    /// E2 已确认、请求在途
    case committing
    /// D5 resolve 态：按钮消失，key 改为「已由你确认 · 22:43」，字段保留便于回看
    case resolved(at: Date, written: [String])
    /// 用户点了「这次不算」：记 rejected 保留，不进时间线（D14）
    case rejected
    /// > 30 分钟未确认：置灰 + 一键重新确认
    case stale
    /// 410 首次：置灰 + 一键重新确认（比 stale 多一句服务端口径）
    case needsReconfirm(String)
    /// 409：状态流转矩阵之外的边，按矩阵回落成中性提示
    case conflict(String)
    /// > 24h 或重新确认仍 410：降级为「这次没确认，已跳过」，无红点无计数
    case skipped

    var isInteractive: Bool {
        switch self {
        case .open, .conflict: return true
        default: return false
        }
    }
}

/// D11 依据行：折叠的工具轨迹摘要，展开后进 E3。中性排版，不出现置信度百分比。
struct ChatTracePart {
    let id: UUID
    var trace: ToolTraceDTO
    var expanded = false
}

/// D12 Context Builder 5 层：只在追溯视图出现（原型 1626 行）。
struct ChatLayersPart {
    let id: UUID
    var reads: Int
    var writes: Int
}

/// D14 纠正入口：三选一，分别对应 invalidated / memory_feedback / valid_until。
struct ChatCorrectionPart {
    let id: UUID
    var reference: String
    var choice: ChatCorrectionChoice?
}

/// D11 写入回执：内容逐字来自 commit 响应的 `written[]`，客户端不补写表名之外的判断。
struct ChatReceiptPart {
    let id: UUID
    var rows: [String]
    var traceID: UUID?
    var goalPatchNote: String?
}

/// D16 主动提醒进入会话：一条带来源行的 AI 消息，不是弹窗、不是角标。
struct ChatProactiveStampPart {
    let id: UUID
    var stamp: String
}

enum ChatPart: Identifiable {
    case text(ChatTextPart)
    case attribution(ChatAttributionPart)
    case replyChips(ChatReplyChipsPart)
    case draft(ChatDraftPart)
    case trace(ChatTracePart)
    case contextLayers(ChatLayersPart)
    case correction(ChatCorrectionPart)
    case receipt(ChatReceiptPart)
    case proactiveStamp(ChatProactiveStampPart)

    var isCorrection: Bool {
        if case .correction = self { return true }
        return false
    }

    var id: UUID {
        switch self {
        case .text(let p): return p.id
        case .attribution(let p): return p.id
        case .replyChips(let p): return p.id
        case .draft(let p): return p.id
        case .trace(let p): return p.id
        case .contextLayers(let p): return p.id
        case .correction(let p): return p.id
        case .receipt(let p): return p.id
        case .proactiveStamp(let p): return p.id
        }
    }
}

struct ChatMessage: Identifiable {
    let id: UUID
    let role: ChatRole
    var parts: [ChatPart]
    let createdAt: Date
    /// 单主会话 + current_focus 游标：每条消息记下当时在聊哪个目标，E4 因此能按目标归档。
    var focusGoalID: UUID?
    var delivery: ChatDelivery = .sent
    var serverMessageID: UUID?
}

// MARK: - E5 记忆纠正

/// E5 的三选一。原型 1631 行：只给一个「删除记忆」太粗。
enum ChatCorrectionChoice: String, CaseIterable, Identifiable {
    case conclusionWrong
    case evidenceWrong
    case temporarilyWrong

    var id: String { rawValue }

    var label: String {
        switch self {
        case .conclusionWrong: return "① 结论不对"
        case .evidenceWrong: return "② 依据的记录不对"
        case .temporarilyWrong: return "③ 只是现在不对"
        }
    }

    /// 提交后写下去的东西（原型 1489 行）。
    var effect: String {
        switch self {
        case .conclusionWrong: return "记忆标 invalidated，并从下次上下文移除"
        case .evidenceWrong: return "写 memory_feedback，这条记忆重算"
        case .temporarilyWrong: return "valid_until = 今天，明天起不再引用"
        }
    }
}

/// E5 的本地回执记录。
struct ChatMemoryCorrection: Identifiable {
    let id = UUID()
    let messageID: UUID
    let choice: ChatCorrectionChoice
    let at: Date
}

// MARK: - 焦点与历史

/// E6 焦点候选、D15 焦点横幅的数据源。全部来自 `GET /v1/goals` 的服务端字段。
struct ChatFocusTarget: Identifiable, Equatable {
    let id: UUID
    let title: String
    let caption: String
    let status: GoalStatus
}

/// E4 历史切片：同一会话按 `current_focus` 归组（原型 2097 行）。
struct ChatHistoryGroup: Identifiable {
    let id: UUID?
    let title: String
    let caption: String
    let rounds: Int
    let lastAt: Date
    /// 只陈述本会话里发生过的草案类型，不做待办计数。
    let outcome: String
}

// MARK: - ViewModel

@MainActor
@Observable
final class ChatViewModel {

    let backend: LifeMateBackend

    // MARK: 页面状态

    private(set) var messages: [ChatMessage] = []
    /// D9 输入区文本。输入为空时发送置灰。
    var draftText = ""
    private(set) var isStreaming = false
    /// D18 打断后已生成内容保留并标注。
    private(set) var lastAssistantID: UUID?
    /// 卡片置灰要随时间变化，60s 走一格，不做逐秒动画。
    private(set) var now = Date()
    /// D17：断网期间输入框可用、卡片按钮置灰并提示「恢复网络后可确认」。
    private(set) var isOffline = false
    private(set) var notice: String?

    // MARK: 浮层路由
    //
    // E2 是唯一写入口，因此单独用 `pendingCommit` 表达，不混进 sheet 枚举：
    // 只有它对应的 alert「确认」按钮会调 `commitDraft`。

    private(set) var pendingCommit: ChatCommitIntent?
    var sheet: ChatSheet?
    /// D1「‹ 会话」按钮与消息追加共用的滚动指令。
    var scrollRequest: ChatScrollTarget?

    // MARK: 焦点游标

    /// 与 `AppModel.currentFocusGoalID` 双向同步；切换焦点不清空会话。
    var focusGoalID: UUID? {
        didSet { if focusGoalID != oldValue { onFocusChange?(focusGoalID) } }
    }
    var onFocusChange: ((UUID?) -> Void)?
    private(set) var focusTargets: [ChatFocusTarget] = []
    /// 本地草案确认后的局部补丁回显（`goal_patch`），不重拉整页。
    private(set) var focusPatchNote: String?

    // MARK: 内部

    /// 单主会话（原型 2097 行），会话 id 只在本机有效，服务端按主题归档。
    private let conversationID = UUID()
    private var streamTask: Task<Void, Never>?
    private var clockTask: Task<Void, Never>?
    /// E5 的本地记录，仅用于「撤回本次主动提醒后不再重复出现」。
    private(set) var corrections: [ChatMemoryCorrection] = []
    private var retractedProactiveGoalIDs: Set<UUID> = []
    private var lastUserText: String = ""
    private var lastClientMessageID: UUID?

    /// 草案置灰阈值：>30 分钟未确认（页面状态矩阵 · 草案过期）。
    static let staleInterval: TimeInterval = 30 * 60
    /// 草案降级阈值：>24 小时未确认。
    static let skipInterval: TimeInterval = 24 * 3600

    init(backend: LifeMateBackend) {
        self.backend = backend
    }

    // MARK: - 生命周期

    /// 进入页面。`seeded` 只为验收/预览提供原型逐字消息流，正常进入是空的单主会话。
    func begin(seeded: ChatScene? = nil, focus: UUID? = nil) {
        if focusGoalID == nil { focusGoalID = focus }
        startClock()
        if let seeded {
            messages = ChatTranscript.seed(for: seeded, now: Date(), focus: focusGoalID)
            lastAssistantID = messages.last?.id
        } else if messages.isEmpty {
            // 空会话态：一条开放提问，不做功能介绍轮播、不给 6 个建议 prompt。
            messages = [ChatMessage(id: UUID(),
                                    role: .assistant,
                                    parts: [.text(.init(id: UUID(), text: ChatCopy.openQuestion))],
                                    createdAt: Date(),
                                    focusGoalID: focusGoalID)]
            lastAssistantID = messages.first?.id
        }
        kickFocusLoad()
    }

    /// 验收样张：把第一张草案卡推进到指定生命周期，用来对照 D5 与页面状态矩阵。
    func apply(_ fixture: ChatDraftFixture) {
        for m in messages.indices {
            for p in messages[m].parts.indices {
                guard case .draft(var part) = messages[m].parts[p] else { continue }
                switch fixture {
                case .expired410:
                    // 换成本机服务端标记为已过期的 draftID，点确认必然拿到 410。
                    part.draft = ChatTranscript.expiredDraft
                    part.expiredNotified = true
                    part.state = .needsReconfirm("这次没确认，草案已过期。")
                case .skippedByAge:
                    part.state = .skipped
                case .resolved:
                    part.state = .resolved(at: part.shownAt.addingTimeInterval(120),
                                           written: part.draft.writePreview)
                }
                messages[m].parts[p] = .draft(part)
                return
            }
        }
    }

    func leave() {
        streamTask?.cancel()
        clockTask?.cancel()
        streamTask = nil
        clockTask = nil
    }

    private func kickFocusLoad() {
        Task { [weak self] in await self?.loadFocusContext() }
    }

    private func startClock() {
        guard clockTask == nil else { return }
        clockTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 60_000_000_000)
                guard let self, !Task.isCancelled else { return }
                self.now = Date()
            }
        }
    }

    /// E6 / D15 / E4 需要的目标标题与阶段说明，取服务端列表字段，客户端不自己排序。
    func loadFocusContext() async {
        do {
            let list = try await backend.fetchGoalList(section: .all)
            focusTargets = list.goals.map {
                ChatFocusTarget(id: $0.goalID,
                                title: $0.title,
                                caption: "\($0.milestoneCaption) · \($0.status.displayLabel)",
                                status: $0.status)
            }
        } catch {
            focusTargets = []
        }
    }

    var focusTarget: ChatFocusTarget? {
        guard let focusGoalID else { return nil }
        return focusTargets.first { $0.id == focusGoalID }
    }

    /// D15 只在系统已锁定 current_focus 且与最近对话相关时出现，否则顶部保持干净。
    var showsFocusBanner: Bool {
        guard focusTarget != nil else { return false }
        return messages.reversed().contains { $0.role == .user }
    }

    // MARK: - 发送与流式（D2 / D18 / D17）

    /// D8 chips 与 D9 发送共用这一个出口：点击 chips 等于发一句话。
    func send(_ text: String? = nil) {
        let content = (text ?? draftText)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !content.isEmpty else { return }
        if isStreaming { interrupt() }

        draftText = ""
        lastUserText = content
        let clientID = UUID()
        lastClientMessageID = clientID

        // 乐观更新：用户气泡先本地渲染，用 client_message_id 对账，失败再标未送达。
        messages.append(ChatMessage(id: clientID,
                                    role: .user,
                                    parts: [.text(.init(id: UUID(), text: content))],
                                    createdAt: now,
                                    focusGoalID: focusGoalID,
                                    delivery: .sending))
        let assistantID = UUID()
        messages.append(ChatMessage(id: assistantID,
                                    role: .assistant,
                                    parts: [],
                                    createdAt: now,
                                    focusGoalID: focusGoalID))
        lastAssistantID = assistantID
        isStreaming = true
        notice = nil

        streamTask = Task { [weak self] in
            await self?.consume(text: content, clientMessageID: clientID, assistantMessageID: assistantID)
        }
    }

    /// D17 重发：复用同一个 `client_message_id`，服务端据此不重复写入。
    func resend(messageID: UUID) {
        guard messageID == lastClientMessageID, !isStreaming else { return }
        guard let index = messages.firstIndex(where: { $0.id == messageID }) else { return }
        messages[index].delivery = .sending
        let assistantID = UUID()
        messages.append(ChatMessage(id: assistantID,
                                    role: .assistant,
                                    parts: [],
                                    createdAt: now,
                                    focusGoalID: focusGoalID))
        lastAssistantID = assistantID
        isStreaming = true
        let retryText = lastUserText
        streamTask = Task { [weak self] in
            await self?.consume(text: retryText, clientMessageID: messageID, assistantMessageID: assistantID)
        }
    }

    /// D18：点输入区即可打断，已生成内容保留并标注「已中断」。
    func interrupt() {
        streamTask?.cancel()
        streamTask = nil
        isStreaming = false
        if let id = lastAssistantID, let index = messageIndex(id) {
            mutateParts(of: index) { parts in
                guard case .text(var part)? = parts.first, part.text.isEmpty == false else { return }
                part.interrupted = true
                parts[0] = .text(part)
            }
        }
        notice = "已中断，前面生成的内容保留在这里。"
    }

    private func consume(text: String, clientMessageID: UUID, assistantMessageID: UUID) async {
        let stream = backend.sendChat(text: text,
                                      conversationID: conversationID,
                                      currentFocusGoalID: focusGoalID,
                                      clientMessageID: clientMessageID)
        var sawDone = false
        var sawDelta = false
        for await event in stream {
            if Task.isCancelled { break }
            switch event {
            case .messageDelta(let chunk):
                sawDelta = true
                appendDelta(chunk, to: assistantMessageID)
                // 连接已建立并回数据 = 这条已送达，D17 的 sending → sent。
                setDelivery(clientMessageID, .sent)
            case .cardDraft(let card):
                attach(card, after: assistantMessageID)
            case .trace(let trace):
                attach(trace, to: assistantMessageID)
            case .messageDone(let serverID):
                sawDone = true
                setDelivery(clientMessageID, .sent)
                if let index = messageIndex(assistantMessageID) {
                    messages[index].serverMessageID = serverID
                }
            case .error(let error):
                handleStreamError(error,
                                  clientMessageID: clientMessageID,
                                  assistantMessageID: assistantMessageID)
            }
        }
        if Task.isCancelled {
            markInterrupted(assistantMessageID)
        } else if !sawDone && !sawDelta {
            // 一个字节都没回来：按未送达处理，重发带同一幂等键。
            setDelivery(clientMessageID, .failed(ChatCopy.notDelivered, canRetry: true))
        }
        isStreaming = false
    }

    private func handleStreamError(_ error: BackendError,
                                   clientMessageID: UUID,
                                   assistantMessageID: UUID) {
        let hint = BackendUserMessage(error)
        isOffline = hint.canRetry && error.isTransportFailure
        setDelivery(clientMessageID, hint.canRetry
                    ? .failed(hint.text, canRetry: true)
                    : .sent)
        if let index = messageIndex(assistantMessageID) {
            let hasText = messages[index].parts.contains {
                if case .text(let part) = $0 { return !part.text.isEmpty }
                return false
            }
            // 原型 1657 行注释：流内错误时前面的 delta 保留，卡片降级。
            if !hasText {
                messages[index].parts = [.text(.init(id: UUID(), text: hint.text))]
            }
        }
        if hint.canRetry { notice = hint.text }
    }

    // MARK: - SSE 事件落地

    private func appendDelta(_ chunk: String, to messageID: UUID) {
        guard let index = messageIndex(messageID) else { return }
        if case .text(var part)? = messages[index].parts.first {
            part.text += chunk
            messages[index].parts[0] = .text(part)
        } else {
            messages[index].parts.insert(.text(.init(id: UUID(), text: chunk)), at: 0)
        }
    }

    private func markInterrupted(_ messageID: UUID) {
        guard let index = messageIndex(messageID) else { return }
        mutateParts(of: index) { parts in
            guard case .text(var part)? = parts.first else { return }
            part.interrupted = true
            parts[0] = .text(part)
        }
    }

    /// 草案卡挂载。页面状态矩阵「有未确认草案」：同类意图再来不重复出卡，改为在旧卡上追问。
    private func attach(_ card: DraftCardDTO, after textMessageID: UUID) {
        if let slot = openDraftSlot(matchingKind: card.kind) {
            messages[slot.message].parts[slot.part] = .draft(ChatDraftPart(id: UUID(),
                                                                           draft: card,
                                                                           shownAt: now))
            return
        }
        // D6 与 D7 是两条消息：goal_id 有多个候选且值为空时，先单独问归属。
        if let ambiguous = ambiguousField(in: card) {
            messages.append(ChatMessage(id: UUID(),
                                        role: .assistant,
                                        parts: [.attribution(.init(id: UUID(),
                                                                   fieldKey: ambiguous.key,
                                                                   candidates: ambiguous.candidates,
                                                                   selectedID: nil,
                                                                   allowsUnrelated: true))],
                                        createdAt: now,
                                        focusGoalID: focusGoalID))
        }
        messages.append(ChatMessage(id: UUID(),
                                    role: .assistant,
                                    parts: [.draft(.init(id: UUID(), draft: card, shownAt: now))],
                                    createdAt: now,
                                    focusGoalID: focusGoalID))
        lastAssistantID = messages.last?.id
    }

    private func attach(_ trace: ToolTraceDTO, to messageID: UUID) {
        guard let index = messageIndex(messageID) else { return }
        messages[index].parts.append(.trace(.init(id: UUID(), trace: trace)))
    }

    private func ambiguousField(in card: DraftCardDTO) -> (key: String, candidates: [DraftFieldDTO.Candidate])? {
        for field in card.fields where field.value == nil {
            if let candidates = field.candidates, candidates.count >= 2 {
                return (field.key, candidates)
            }
        }
        return nil
    }

    private func openDraftSlot(matchingKind kind: DraftKind) -> (message: Int, part: Int)? {
        for m in stride(from: messages.count - 1, through: 0, by: -1) {
            for p in stride(from: messages[m].parts.count - 1, through: 0, by: -1) {
                if case .draft(let part) = messages[m].parts[p],
                   part.draft.kind == kind,
                   effectiveState(of: part).isInteractive {
                    return (m, p)
                }
            }
        }
        return nil
    }

    // MARK: - 草案卡交互

    /// E1 保存的字段改动。改完回到卡片，仍需 E2（原型浮层索引 E1 行）。
    func updateField(draftID: UUID, key: String, to value: DraftValue?) {
        mutateDraft(draftID) { part in
            part.edits[key] = value
        }
    }

    /// D6 归属确认 chips：选完只改后面那张卡的字段，仍然停在草案态，不产生任何写。
    func chooseAttribution(messageID: UUID, fieldKey: String, goalID: UUID?) {
        markAttributionSelected(messageID: messageID, goalID: goalID)
        guard let draftID = firstInteractiveDraft(withField: fieldKey) else { return }
        updateField(draftID: draftID, key: fieldKey, to: goalID.map { DraftValue.uuid($0) })
    }

    func markAttributionSelected(messageID: UUID, goalID: UUID?) {
        guard let index = messageIndex(messageID) else { return }
        mutateParts(of: index) { parts in
            guard case .attribution(var part)? = parts.first else { return }
            part.selectedID = goalID
            parts[0] = .attribution(part)
        }
    }

    /// 找第一张带该字段且仍可操作的草案卡（D6 的 chips 永远指向它后面的那张卡）。
    private func firstInteractiveDraft(withField key: String) -> UUID? {
        for message in messages {
            for part in message.parts {
                if case .draft(let draft) = part,
                   draft.draft.fields.contains(where: { $0.key == key }),
                   effectiveState(of: draft).isInteractive {
                    return draft.draft.draftID
                }
            }
        }
        return nil
    }

    /// E2 的唯一触发点：把待确认的草案挂在 `pendingCommit`，弹出血缘提示。
    func requestCommit(draftID: UUID) {
        guard let part = draftPart(draftID), effectiveState(of: part).isInteractive, !isOffline else { return }
        // write_preview 逐字来自服务端，客户端只带一份用于渲染（原型 1737 行）。
        pendingCommit = ChatCommitIntent(draftID: draftID,
                                        kind: part.draft.kind,
                                        preview: part.draft.writePreview,
                                        modified: part.hasEdits)
    }

    func dismissCommit() {
        pendingCommit = nil
    }

    /// E2 的「确认」——全页面唯一调用写接口的地方（decision=modify 仅在有 E1 改动时）。
    func confirmCommit() async {
        guard let intent = pendingCommit else { return }
        pendingCommit = nil
        guard let part = draftPart(intent.draftID) else { return }
        await commit(draftID: intent.draftID,
                     fields: part.outgoingFields,
                     decision: part.hasEdits ? .modify : .confirm)
    }

    private func commit(draftID: UUID, fields: [String: DraftValue], decision: DraftDecision) async {
        mutateDraft(draftID) { $0.state = .committing }
        do {
            let result = try await backend.commitDraft(draftID: draftID, decision: decision, fields: fields)
            let rows = result.written.map { "\($0.table) · \($0.status.rawValue)" }
            mutateDraft(draftID) { $0.state = .resolved(at: now, written: rows) }
            isOffline = false
            if let patch = result.goalPatch, let at = patch.lastActivityAt {
                focusPatchNote = "goal_patch.last_activity_at = \(ChatCopy.time(at))"
            }
            // D11：写入回执作为独立一条 AI 消息出现，逐字复述服务端 written[]。
            messages.append(ChatMessage(id: UUID(),
                                        role: .assistant,
                                        parts: [.receipt(.init(id: UUID(),
                                                               rows: rows,
                                                               traceID: traceID(of: draftID),
                                                               goalPatchNote: focusPatchNote))],
                                        createdAt: now,
                                        focusGoalID: focusGoalID))
            lastAssistantID = messages.last?.id
        } catch let error as BackendError {
            applyCommitError(error, draftID: draftID)
        } catch {
            // 契约上只可能抛 BackendError；真出现别的错误也回到可操作态，不静默失败。
            mutateDraft(draftID) { $0.state = .open }
            notice = ChatCopy.commitFailed
        }
    }

    private func applyCommitError(_ error: BackendError, draftID: UUID) {
        switch error {
        case .invalidTransition:
            // 409 按意图×写入矩阵回落：不静默失败、不红色、不催促，只说状态已变。
            let message = BackendUserMessage(error)
            mutateDraft(draftID) { $0.state = .conflict(message.text.isEmpty
                                                        ? ChatCopy.stateChanged
                                                        : message.text) }
        case .draftExpired:
            if draftPart(draftID)?.expiredNotified == true {
                mutateDraft(draftID) { $0.state = .skipped }
            } else {
                mutateDraft(draftID) {
                    $0.expiredNotified = true
                    $0.state = .needsReconfirm("这次没确认，草案已过期。")
                }
            }
        case .rescheduleRequired(_, _, let message):
            mutateDraft(draftID) { $0.state = .conflict(message) }
        default:
            let hint = BackendUserMessage(error)
            isOffline = error.isTransportFailure
            mutateDraft(draftID) { $0.state = .conflict(hint.text) }
        }
    }

    /// 「这次不算」：decision=reject，服务端只留 rejected 标记，业务表 0 行（矩阵 record_action 列）。
    func reject(draftID: UUID) async {
        mutateDraft(draftID) { $0.state = .committing }
        do {
            _ = try await backend.commitDraft(draftID: draftID, decision: .reject, fields: [:])
            mutateDraft(draftID) { $0.state = .rejected }
        } catch let error as BackendError {
            applyCommitError(error, draftID: draftID)
        } catch {
            mutateDraft(draftID) { $0.state = .open }
        }
    }

    /// 置灰草案的「一键重新确认」：卡片恢复可操作，再走一次 E2。
    func renew(draftID: UUID) {
        mutateDraft(draftID) { $0.state = .open }
    }

    /// E5 记忆纠正：唯一不需要 E2 的写入（原型 1736 行）。
    /// `LifeMateBackend` 契约里没有 memory_feedback 端点，因此先在会话内落一条
    /// 本地纠正记录并撤回对应的主动提醒卡；有端点后只替换这一处实现。
    func correctMemory(messageID: UUID, choice: ChatCorrectionChoice) {
        corrections.append(ChatMemoryCorrection(messageID: messageID, choice: choice, at: now))
        if let index = messageIndex(messageID) {
            mutateParts(of: index) { parts in
                for p in parts.indices where parts[p].isCorrection {
                    if case .correction(var part) = parts[p] {
                        part.choice = choice
                        parts[p] = .correction(part)
                    }
                    break
                }
            }
            let goalID = messages[index].focusGoalID
            if let goalID { retractedProactiveGoalIDs.insert(goalID) }
        }
        sheet = nil
    }

    func retractProactiveReminder(messageID: UUID, goalID: UUID?) {
        guard let goalID else { return }
        retractedProactiveGoalIDs.insert(goalID)
        sheet = nil
    }

    func isProactiveRetracted(_ goalID: UUID?) -> Bool {
        guard let goalID else { return false }
        return retractedProactiveGoalIDs.contains(goalID)
    }

    /// E6 切换焦点 = 重建上下文，但保留本会话已有消息，不清空历史（原型 1503 行）。
    func switchFocus(to goalID: UUID?) {
        focusGoalID = goalID
        sheet = nil
        notice = "已换成「\(focusTarget?.title ?? "不聊具体的事")」，上面的对话还在。"
    }

    func clearNotice() { notice = nil }

    // MARK: - 派生

    /// 卡片展示态：叠加时间降级（>30 分钟置灰、>24 小时跳过）。
    func effectiveState(of part: ChatDraftPart) -> ChatDraftState {
        let age = now.timeIntervalSince(part.shownAt)
        switch part.state {
        case .open where age > Self.skipInterval:
            return .skipped
        case .open where age > Self.staleInterval:
            return .stale
        case .needsReconfirm where age > Self.skipInterval:
            return .skipped
        case .stale where age > Self.skipInterval:
            return .skipped
        default:
            return part.state
        }
    }

    func draftPart(_ draftID: UUID) -> ChatDraftPart? {
        for message in messages {
            for part in message.parts {
                if case .draft(let draft) = part, draft.draft.draftID == draftID { return draft }
            }
        }
        return nil
    }

    func tracePart(_ traceID: UUID) -> ChatTracePart? {
        for message in messages {
            for part in message.parts {
                if case .trace(let trace) = part, trace.id == traceID { return trace }
            }
        }
        return nil
    }

    /// 预览/验收用：把一张现成的草案卡（或一段 trace）放进消息流，
    /// 使 E1 → E2 → commit 的链路可以脱离网络单独检查。
    func adopt(part: ChatDraftPart) {
        messages.append(ChatMessage(id: UUID(), role: .assistant, parts: [.draft(part)],
                                    createdAt: now, focusGoalID: focusGoalID))
    }

    func adopt(trace: ToolTraceDTO) {
        messages.append(ChatMessage(id: UUID(), role: .assistant,
                                    parts: [.trace(.init(id: UUID(), trace: trace, expanded: true))],
                                    createdAt: now, focusGoalID: focusGoalID))
    }

    /// E4 历史切片：按 current_focus 归组，不按时间平铺。只读。
    var historyGroups: [ChatHistoryGroup] {
        var order: [UUID?] = []
        var buckets: [String: [ChatMessage]] = [:]
        for message in messages {
            let key = message.focusGoalID.map { $0.uuidString } ?? "none"
            if buckets[key] == nil {
                buckets[key] = []
                order.append(message.focusGoalID)
            }
            buckets[key]?.append(message)
        }
        return order.reversed().compactMap { goalID -> ChatHistoryGroup? in
            let key = goalID.map { $0.uuidString } ?? "none"
            guard let group = buckets[key], !group.isEmpty else { return nil }
            let rounds = group.filter { $0.role == .user }.count
            let drafts = group.flatMap(\.parts).compactMap { part -> DraftKind? in
                if case .draft(let draft) = part { return draft.draft.kind }
                return nil
            }
            let outcome: String
            if drafts.contains(.planDraft) { outcome = "产生了 1 次计划调整" }
            else if drafts.contains(.recoveryDraft) { outcome = "待恢复讨论中" }
            else if !drafts.isEmpty { outcome = "产生了 \(drafts.count) 张待确认草案" }
            else { outcome = "未产生记录" }
            return ChatHistoryGroup(id: goalID,
                                    title: goalID.flatMap { id in focusTargets.first { $0.id == id }?.title } ?? "随便聊聊",
                                    caption: ChatCopy.dayTime(group.last?.createdAt ?? now),
                                    rounds: rounds,
                                    lastAt: group.last?.createdAt ?? now,
                                    outcome: outcome)
        }
    }

    // MARK: - 小工具

    private func messageIndex(_ id: UUID) -> Int? { messages.firstIndex { $0.id == id } }

    /// D17 送达态回写：按 `client_message_id` 对账，不动消息内容。
    private func setDelivery(_ clientMessageID: UUID, _ delivery: ChatDelivery) {
        guard let index = messageIndex(clientMessageID) else { return }
        if messages[index].delivery == delivery { return }
        messages[index].delivery = delivery
    }

    private func mutateParts(of index: Int, _ body: (inout [ChatPart]) -> Void) {
        var parts = messages[index].parts
        body(&parts)
        messages[index].parts = parts
    }

    private func mutateDraft(_ draftID: UUID, _ body: (inout ChatDraftPart) -> Void) {
        for m in messages.indices {
            for p in messages[m].parts.indices {
                if case .draft(var part) = messages[m].parts[p], part.draft.draftID == draftID {
                    body(&part)
                    messages[m].parts[p] = .draft(part)
                    return
                }
            }
        }
    }

    private func traceID(of draftID: UUID) -> UUID? {
        guard draftPart(draftID) != nil else { return nil }
        // 取最近一段轨迹：E2 之后的「查看这次调用了哪些工具」指向本轮 trace 事件。
        for message in messages.reversed() {
            for part in message.parts.reversed() {
                if case .trace(let trace) = part { return trace.id }
            }
        }
        return nil
    }
}

// MARK: - 浮层路由

/// 滚动目标。
enum ChatScrollTarget: Equatable {
    case top
    case bottom
}

/// 草案卡生命周期的验收样张（原型 D5 1570 行 / 页面状态矩阵 1699 行）。
enum ChatDraftFixture: String, CaseIterable, Identifiable {
    /// 410 draft_expired：置灰 + 一键重新确认。
    case expired410
    /// > 24h 未确认：降级为「这次没确认，已跳过」。
    case skippedByAge
    /// 已确认态：按钮消失，key 改为「已由你确认 · HH:mm」，字段保留。
    case resolved

    var id: String { rawValue }
}

/// E2 居中 alert 的数据：只带服务端 `write_preview`，客户端不拼。
struct ChatCommitIntent: Identifiable, Equatable {
    let draftID: UUID
    let kind: DraftKind
    let preview: [String]
    let modified: Bool
    var id: UUID { draftID }
}

/// E1 / E3 / E4 / E5 / E6 底部 sheet。
enum ChatSheet: Identifiable, Equatable {
    case editor(UUID)
    case trace(UUID)
    case history
    case memoryFix(UUID)
    case focus

    var id: String {
        switch self {
        case .editor(let id): return "editor-\(id)"
        case .trace(let id): return "trace-\(id)"
        case .history: return "history"
        case .memoryFix(let id): return "memory-\(id)"
        case .focus: return "focus"
        }
    }
}

extension BackendError {
    /// 传输层失败才走 D17 的未送达 + 重发分支。
    var isTransportFailure: Bool {
        switch self {
        case .network, .rateLimited: return true
        default: return false
        }
    }
}

// MARK: - 界面文案
//
// 原型红线自查 1716 行：页面不出现「任务」「事件」「记忆」等系统词，
// 技术串只在依据行出现且配中文说明。全部文案在此一处，视图不另写。
enum ChatCopy {
    static let placeholder = "想到什么就说，不用先选分类…"
    static let openQuestion = "最近有什么事一直在你心里？"
    static let notDelivered = "没连上，这条还没送达"
    static let stateChanged = "目标/任务当前状态已变，请重新确认"
    static let skipped = "这次没确认，已跳过"
    static let offlineHint = "恢复网络后可确认"
    static let commitFailed = "确认没有成功，卡片保留在这里，可以再试一次。"
    static let streamTail = "正在输入"
    static let interrupted = "已中断"

    static func time(_ date: Date) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "zh_CN")
        f.dateFormat = "HH:mm"
        return f.string(from: date)
    }

    static func dayTime(_ date: Date) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "zh_CN")
        f.dateFormat = "MM-dd HH:mm"
        return f.string(from: date)
    }
}
