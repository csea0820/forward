import Foundation
import LifeMateKit

// chat-a…chat-e 五个页面态的样张。文案逐字来自原型 `#chat` 的五个 `.sview`
// （1243–1419 行），只给 `#Preview` 与验收对照用；真机运行由 SSE 事件填充消息流。

enum ChatTranscript {

    /// 与 MockBackend 的 fixture 对齐，保证 E4/E6 的标题能解析出来。
    enum goals {
        static let recommendedSystem = UUID(uuidString: "00000000-0000-0000-0000-0000000000a1")!
        static let fitness = UUID(uuidString: "00000000-0000-0000-0000-0000000000a2")!
        static let language = UUID(uuidString: "00000000-0000-0000-0000-0000000000a3")!
    }

    /// chat-a 的 goal_draft（原型 1264–1281 行）。
    static let goalDraft = DraftCardDTO(
        kind: .goalDraft,
        draftID: UUID(uuidString: "00000000-0000-0000-0000-00000000d001")!,
        fields: [
            DraftFieldDTO(key: "name", value: .string("系统学习推荐算法"), candidates: nil, origin: .quote),
            DraftFieldDTO(key: "domain", value: .string("career"), candidates: nil, origin: .inferred),
            DraftFieldDTO(key: "motivation", value: .string("转岗准备 · 已说两次"), candidates: nil, origin: .inferred),
            DraftFieldDTO(key: "success_snapshot", value: .string("跑通一个端到端项目"), candidates: nil, origin: .quote),
            DraftFieldDTO(key: "start_mode", value: .string("定时 · 每周三 20:00"), candidates: nil, origin: .quote),
        ],
        writePreview: [
            "goals ← 系统学习推荐目标",
            "tasks ← 第 1 步「盘点现有代码」· 12-03",
        ]
    )

    /// chat-b 的 action_draft（原型 1307–1317 行）：goal_id 候选为空值，触发 D6。
    static let actionDraft = DraftCardDTO(
        kind: .actionDraft,
        draftID: UUID(uuidString: "00000000-0000-0000-0000-00000000d002")!,
        fields: [
            DraftFieldDTO(key: "content", value: .string("跑步 5 公里"), candidates: nil, origin: .quote),
            DraftFieldDTO(key: "goal_id", value: nil, candidates: [
                .init(goalID: goals.fitness, title: "晨跑打卡"),
                .init(goalID: goals.language, title: "英语口语"),
                .init(goalID: goals.recommendedSystem, title: "系统学推荐"),
            ], origin: .absent),
            DraftFieldDTO(key: "occurred_at", value: .date(startOfDay(2026, 11, 27)), candidates: nil, origin: .quote),
        ],
        writePreview: [
            "records ← 跑步 5 公里 · 2026-11-27",
            "goals ← last_activity_at 更新",
        ]
    )

    /// chat-c 的 plan_draft（原型 1334–1342 行）。
    static let planDraft = DraftCardDTO(
        kind: .planDraft,
        draftID: UUID(uuidString: "00000000-0000-0000-0000-00000000d003")!,
        fields: [
            DraftFieldDTO(key: "change_note", value: .string("本周三「深度学习 90 分钟」"), candidates: nil, origin: .quote),
            DraftFieldDTO(key: "due_at", value: nil, candidates: nil, origin: .absent),
        ],
        writePreview: [
            "tasks ← 1 行 due_at 改期",
            "goal_events ← reschedule 一条",
        ]
    )

    /// chat-d 的 recovery_draft（原型 1360–1368 行）。
    static let recoveryDraft = DraftCardDTO(
        kind: .recoveryDraft,
        draftID: UUID(uuidString: "00000000-0000-0000-0000-00000000d004")!,
        fields: [
            DraftFieldDTO(key: "name", value: .string("晨跑打卡"), candidates: nil, origin: .quote),
            DraftFieldDTO(key: "content", value: .string("从「这周走 3 次」开始"), candidates: nil, origin: .inferred),
            DraftFieldDTO(key: "due_at", value: nil, candidates: nil, origin: .absent),
        ],
        writePreview: [
            "goals ← paused → in_progress",
            "tasks ← 重建 1 步（新的，不补旧的）",
            "goal_events ← resume_requested",
        ]
    )

    /// 410 样张：draftID 用 MockBackend.expiredDraftID，点确认必然拿到 draft_expired。
    static let expiredDraft = DraftCardDTO(
        kind: .actionDraft,
        draftID: MockBackend.expiredDraftID,
        fields: [
            DraftFieldDTO(key: "content", value: .string("跑步 5 公里"), candidates: nil, origin: .quote),
            DraftFieldDTO(key: "goal_id", value: .uuid(goals.fitness), candidates: nil, origin: .inferred),
        ],
        writePreview: ["records ← 跑步 5 公里 · 2026-11-27"]
    )

    /// D11 展开态（原型 1398–1404 行）。
    static let expandedTrace = ChatTracePart(
        id: UUID(uuidString: "00000000-0000-0000-0000-00000000e001")!,
        trace: ToolTraceDTO(reads: 4, writes: 0, items: [
            .init(tool: "goal.list", effect: .read, evidence: ["goal:晨跑"]),
            .init(tool: "memory.search", effect: .read, evidence: ["mem:2026-11-19"] ),
            .init(tool: "event_log.read", effect: .read, evidence: []),
            .init(tool: "profile.read", effect: .read, evidence: ["occupation"]),
        ]),
        expanded: true
    )

    /// D12 上下文层（原型 1373–1381 行）。
    static let contextLayers = ChatLayersPart(id: UUID(), reads: 4, writes: 0)

    // MARK: - 页面态装配

    static func seed(for scene: ChatScene, now: Date, focus: UUID?) -> [ChatMessage] {
        switch scene {
        case .createGoal: return createGoal(now: now, focus: focus)
        case .recordAction: return recordAction(now: now, focus: focus)
        case .adjustPlan: return adjustPlan(now: now, focus: focus)
        case .resumeRecovery: return resumeRecovery(now: now, focus: focus)
        case .traceContext: return traceContext(now: now, focus: focus)
        }
    }

    /// chat-a 创建目标 · D4 + D8
    private static func createGoal(now: Date, focus: UUID?) -> [ChatMessage] {
        [
            message(.user, [.text(.init(id: UUID(), text: "我想把「推荐算法系统」定成一个正式目标，每周投入 5 小时，一直做到年底"))],
                    at: now.addingTimeInterval(-300), focus: focus),
            message(.assistant, [
                .text(.init(id: UUID(),
                            text: "记下了。我不替你决定哪个更重要，下面这张卡是我理解到的，你看哪里不对。")),
            ], at: now.addingTimeInterval(-280), focus: focus),
            message(.assistant, [.draft(.init(id: UUID(), draft: goalDraft, shownAt: now))],
                    at: now.addingTimeInterval(-270), focus: focus),
            message(.assistant, [.replyChips(.init(id: UUID(), options: [
                "每周 5 小时是不是太多了？",
                "先从每天 20 分钟开始",
                "把截止改到年底",
            ]))], at: now.addingTimeInterval(-260), focus: focus),
        ]
    }

    /// chat-b 记录行动 · D6 + D7 + D11（归属候选先单独成一条消息）
    private static func recordAction(now: Date, focus: UUID?) -> [ChatMessage] {
        let goalField = actionDraft.fields.first { $0.key == "goal_id" }!
        return [
            message(.user, [.text(.init(id: UUID(), text: "我今天跑了 5 公里"))],
                    at: now.addingTimeInterval(-240), focus: focus, delivery: .sent),
            message(.assistant, [
                .text(.init(id: UUID(), text: "记下了。这条我不确定属于哪个目标，你挑一下：")),
                .attribution(.init(id: UUID(), fieldKey: "goal_id",
                                   candidates: goalField.candidates ?? [],
                                   selectedID: nil, allowsUnrelated: true)),
            ], at: now.addingTimeInterval(-232), focus: focus),
            message(.assistant, [.draft(.init(id: UUID(), draft: actionDraft, shownAt: now))],
                    at: now.addingTimeInterval(-228), focus: focus),
            message(.assistant, [.trace(expandedTrace)], at: now.addingTimeInterval(-224), focus: focus),
        ]
    }

    /// chat-c 调整计划 · D15 + D10
    private static func adjustPlan(now: Date, focus: UUID?) -> [ChatMessage] {
        [
            message(.user, [.text(.init(id: UUID(), text: "这周三我要出差，晚上没法学"))],
                    at: now.addingTimeInterval(-180), focus: goals.recommendedSystem),
            message(.assistant, [.text(.init(id: UUID(),
                            text: "那周三 20:00 那次就不算了。我不替你改时间，你定。"))],
                    at: now.addingTimeInterval(-174), focus: goals.recommendedSystem),
            message(.assistant, [.draft(.init(id: UUID(), draft: planDraft, shownAt: now))],
                    at: now.addingTimeInterval(-170), focus: goals.recommendedSystem),
        ]
    }

    /// chat-d 恢复中断 · D16 + D13 + D17
    private static func resumeRecovery(now: Date, focus: UUID?) -> [ChatMessage] {
        var offline = message(.user, [.text(.init(id: UUID(), text: "这周改成走 3 次就好"))],
                              at: now.addingTimeInterval(-40), focus: goals.fitness)
        offline.delivery = .failed(ChatCopy.notDelivered, canRetry: true)
        return [
            message(.assistant, [
                .proactiveStamp(.init(id: UUID(),
                                      stamp: "AI 主动 · 来源「晨跑打卡」连续 3 天未来 · 不标逾期")),
                .text(.init(id: UUID(),
                            text: "「晨跑」已经 3 天没动了。我没算它逾期 —— 想接着做，还是先放下？")),
            ], at: now.addingTimeInterval(-120), focus: goals.fitness),
            message(.user, [.text(.init(id: UUID(), text: "想继续，但这周太忙"))],
                    at: now.addingTimeInterval(-110), focus: goals.fitness),
            message(.assistant, [.text(.init(id: UUID(),
                            text: "那从最小的第一步重新开始，旧的记录我都留着。"))],
                    at: now.addingTimeInterval(-104), focus: goals.fitness),
            message(.assistant, [.draft(.init(id: UUID(), draft: recoveryDraft, shownAt: now))],
                    at: now.addingTimeInterval(-100), focus: goals.fitness),
            offline,
            message(.assistant, [.text(.init(id: UUID(),
                            text: "刚才那条我没收到。你可以再发一次，我没自己替你发。"))],
                    at: now.addingTimeInterval(-30), focus: goals.fitness),
        ]
    }

    /// chat-e 上下文追溯 · D12 + D11 + D14
    private static func traceContext(now: Date, focus: UUID?) -> [ChatMessage] {
        [
            message(.user, [.text(.init(id: UUID(),
                        text: "为什么你说我「想转岗」？我没这么说过"))],
                    at: now.addingTimeInterval(-90), focus: focus),
            message(.assistant, [
                .text(.init(id: UUID(),
                            text: "这句是我推的，不是你讲的。来源在这里 —— 你 11-19 说过「现在这套系统做到头了」，11-22 点过「岗位路径」。")),
                .trace(expandedTrace),
                .contextLayers(contextLayers),
                .correction(.init(id: UUID(), reference: "mem:2026-11-19", choice: nil)),
            ], at: now.addingTimeInterval(-84), focus: focus),
        ]
    }

    private static func message(_ role: ChatRole, _ parts: [ChatPart], at date: Date,
                               focus: UUID?, delivery: ChatDelivery = .sent) -> ChatMessage {
        ChatMessage(id: UUID(), role: role, parts: parts, createdAt: date,
                    focusGoalID: focus, delivery: delivery)
    }

    private static func startOfDay(_ year: Int, _ month: Int, _ day: Int) -> Date {
        var comps = DateComponents()
        comps.year = year
        comps.month = month
        comps.day = day
        return Calendar.current.date(from: comps) ?? Date()
    }
}
