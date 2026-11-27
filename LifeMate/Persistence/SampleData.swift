import Foundation
import LifeMateKit

// MARK: - 示例数据
//
// 这不是「应用预置的数据」，而是**一份可选的样例数据集**：
// 全新用户首启看不到它，只有在设置里主动「载入示例数据」才会写进本地库，
// 并且随时可以清掉。它同时继续服务于 Preview 与状态流转自测。
//
// 字段口径与 `LocalRecords.swift` 的模型一一对应。
// `idleDays` / `overdueDays` 已改成从 `last_activity_at`、`due_at` 派生，这里不再写死。

enum SampleData {

    /// 一份完整的样例数据集。
    static func store(clock: RelativeClock) -> Store {
        let records = goals(clock: clock)
        let goals = Dictionary(uniqueKeysWithValues: records.map { ($0.id, $0) })
        let ordered = records.sorted { $0.rank < $1.rank }.map(\.id)
        return Store(goals: goals,
                     order: ordered,
                     events: events(clock: clock),
                     drafts: drafts(clock: clock, goals: goals))
    }

    /// 预置两张必错草案，用来验收 410 `draft_expired` 与 409 `invalid_transition`
    /// 两条降级路径（原型 E5 / E6）。真实用户不会看到它们——只有样例数据集里有。
    static func drafts(clock: RelativeClock, goals: [UUID: GoalRecord]) -> [UUID: DraftRecord] {
        let sport = goals.values.first { $0.title == "坚持运动" }
        let review = goals.values.first { $0.title == "整理年度复盘" }
        var result: [UUID: DraftRecord] = [:]
        result[SampleData.expiredDraftID] = DraftRecord(
            id: SampleData.expiredDraftID, kind: .actionDraft, title: "记一次口语练习",
            goalID: sport?.id, taskID: nil, minutes: 20,
            expiresAt: clock.day(-2), resolved: false)
        result[SampleData.conflictDraftID] = DraftRecord(
            id: SampleData.conflictDraftID, kind: .actionDraft, title: "给已结束的目标补一条记录",
            goalID: review?.id, taskID: nil, minutes: 30,
            expiresAt: clock.day(1), resolved: false)
        return result
    }

    /// 提交必然返回 410 的草案 id。
    static let expiredDraftID = UUID(uuidString: "00000000-0000-0000-0000-00000000e410")!
    /// 提交必然返回 409 的草案 id（挂在结束态目标上）。
    static let conflictDraftID = UUID(uuidString: "00000000-0000-0000-0000-00000000e409")!

        static func goals(clock: RelativeClock) -> [GoalRecord] {
        let speaking = UUID(uuidString: "00000000-0000-0000-0000-000000000001")!
        let sport = UUID(uuidString: "00000000-0000-0000-0000-000000000002")!
        let reading = UUID(uuidString: "00000000-0000-0000-0000-000000000003")!
        let review = UUID(uuidString: "00000000-0000-0000-0000-000000000004")!
        let instrument = UUID(uuidString: "00000000-0000-0000-0000-000000000005")!
        let report = UUID(uuidString: "00000000-0000-0000-0000-000000000006")!

        let m1 = UUID(), m2 = UUID(), m3 = UUID()
        let m4 = UUID(), m5 = UUID(), m6 = UUID()
        let m7 = UUID(), m8 = UUID()

        return [
            GoalRecord(
                id: speaking, rank: 2, title: "学习英语口语",
                domainName: "学习成长", domainColor: .sage,
                status: .active, brief: "能在会上用英文把方案讲清楚，不靠翻译。",
                motivation: "下季度要接手海外客户，不想再让同事替我说。",
                expectedOutcome: "能独立完成 30 分钟英文方案讲解。",
                startDate: clock.day(-50), targetDate: clock.day(150),
                lastActivityAt: clock.day(-4), createdAt: clock.day(-50),
                timestamps: .empty,
                milestones: [
                    MilestoneRecord(id: m1, title: "先把耳朵叫醒", status: .completed,
                                    startDate: clock.day(-50), targetDate: clock.day(-20), taskTotal: 4, taskDone: 4),
                    MilestoneRecord(id: m2, title: "建立每天开口的习惯", status: .active,
                                    startDate: clock.day(-20), targetDate: clock.day(20), taskTotal: 4, taskDone: 2),
                    MilestoneRecord(id: m3, title: "整段表达", status: .pending,
                                    startDate: clock.day(20), targetDate: clock.day(90), taskTotal: 4, taskDone: 0)
                ],
                tasks: [
                    // 逾期：todo + due_at 已过 → display_status = overdue
                    TaskRecord(id: UUID(), milestoneID: m2, title: "完成一段 10 分钟听力",
                               status: .todo, estimatedMinutes: 10, startAt: nil, dueAt: clock.day(-6),
                               completedAt: nil, timestamps: .empty),
                    TaskRecord(id: UUID(), milestoneID: m2, title: "跟读一段会议开场白",
                               status: .inProgress, estimatedMinutes: 20, startAt: clock.day(-1), dueAt: clock.day(2),
                               completedAt: nil, timestamps: .empty),
                    TaskRecord(id: UUID(), milestoneID: m2, title: "看完 HSTU 第三课",
                               status: .completed, estimatedMinutes: 80, startAt: clock.day(-4), dueAt: clock.day(-4),
                               completedAt: clock.day(-4), timestamps: StatusTimestamps(completedAt: clock.day(-4))),
                    // 无 due_at 的任务永不逾期（4.4.3 规则 1）
                    TaskRecord(id: UUID(), milestoneID: m3, title: "报名一次口语角",
                               status: .todo, estimatedMinutes: 15, startAt: nil, dueAt: nil,
                               completedAt: nil, timestamps: .empty)
                ],
                memories: [
                    MemoryRecordDTO(id: UUID(), memoryType: .behavioral,
                                    content: "你更容易在晚上坚持", confidence: 0.81,
                                    validUntil: clock.day(8),
                                    evidence: .init(eventIDs: [UUID()], computation: "21:00-23:30 占比 78%")),
                    MemoryRecordDTO(id: UUID(), memoryType: .goalContext,
                                    content: "加班晚归的日子会跳过听力", confidence: 0.62,
                                    validUntil: nil,
                                    evidence: .init(eventIDs: [UUID()], computation: "近 30 天 4 次跳过集中在周三"))
                ],
                activity: .init(last30dCount: 6, caption: "分布不均，但没有完全中断")
            ),
            GoalRecord(
                id: sport, rank: 1, title: "坚持运动",
                domainName: "身体健康", domainColor: .slateblue,
                status: .needsRecovery, brief: "每周动两三次，不为体型，为了有精神。",
                motivation: "去年体检说久坐是最大风险项。",
                expectedOutcome: "连续 8 周每周 ≥2 次。",
                startDate: clock.day(-70), targetDate: clock.day(60),
                lastActivityAt: clock.day(-12), createdAt: clock.day(-70),
                timestamps: .empty,
                milestones: [
                    MilestoneRecord(id: m4, title: "把强度降到能坚持的水位", status: .active,
                                    startDate: clock.day(-30), targetDate: clock.day(10), taskTotal: 4, taskDone: 1)
                ],
                tasks: [
                    // 暂停 + due_at 已过期：点「继续」必须 409 resume_requires_reschedule
                    TaskRecord(id: UUID(), milestoneID: m4, title: "晚饭后走 20 分钟",
                               status: .paused, estimatedMinutes: 20, startAt: clock.day(-9), dueAt: clock.day(-2),
                               completedAt: nil, timestamps: StatusTimestamps(pausedAt: clock.day(-2))),
                    TaskRecord(id: UUID(), milestoneID: m4, title: "周末一次 30 分钟慢跑",
                               status: .todo, estimatedMinutes: 30, startAt: nil, dueAt: clock.day(3),
                               completedAt: nil, timestamps: .empty),
                    TaskRecord(id: UUID(), milestoneID: m4, title: "做一套 10 分钟拉伸",
                               status: .completed, estimatedMinutes: 10, startAt: clock.day(-12), dueAt: clock.day(-12),
                               completedAt: clock.day(-12), timestamps: StatusTimestamps(completedAt: clock.day(-12)))
                ],
                memories: [
                    MemoryRecordDTO(id: UUID(), memoryType: .behavioral,
                                    content: "把时间从 30 分钟降到 15 分钟后，你才真的开始做",
                                    confidence: 0.74, validUntil: clock.day(21),
                                    evidence: .init(eventIDs: [UUID()], computation: "15 分钟完成率 83%，30 分钟 31%"))
                ],
                activity: .init(last30dCount: 2, caption: "最近两周缺少记录")
            ),
            GoalRecord(
                id: reading, rank: 3, title: "读完 12 本书",
                domainName: "精神生活", domainColor: .mauve,
                status: .paused, brief: "一年十二本，读完就好，不做笔记也不打卡。",
                motivation: "想在睡前有二十分钟不碰屏幕。",
                expectedOutcome: nil,
                startDate: clock.day(-120), targetDate: clock.day(200),
                lastActivityAt: clock.day(-26), createdAt: clock.day(-120),
                timestamps: StatusTimestamps(pausedAt: clock.day(-26)),
                milestones: [
                    MilestoneRecord(id: m5, title: "先把三本短篇读完", status: .pending,
                                    startDate: clock.day(-120), targetDate: clock.day(-40), taskTotal: 3, taskDone: 1)
                ],
                tasks: [
                    TaskRecord(id: UUID(), milestoneID: m5, title: "读完《斯通纳》第三章",
                               status: .paused, estimatedMinutes: 25, startAt: clock.day(-30), dueAt: nil,
                               completedAt: nil, timestamps: StatusTimestamps(pausedAt: clock.day(-26)))
                ],
                memories: [],
                activity: .init(last30dCount: 0, caption: "这段时间没有记录")
            ),
            GoalRecord(
                id: review, rank: 4, title: "整理年度复盘",
                domainName: "精神生活", domainColor: .mauve,
                status: .completed, brief: "把这一年做成的事写下来。",
                motivation: "年底总说不清自己做了什么。",
                expectedOutcome: "一份能给自己看的复盘文档。",
                startDate: clock.day(-40), targetDate: clock.day(-5),
                lastActivityAt: clock.day(-5), createdAt: clock.day(-40),
                timestamps: StatusTimestamps(completedAt: clock.day(-5)),
                milestones: [
                    MilestoneRecord(id: m6, title: "列清单并写完", status: .completed,
                                    startDate: clock.day(-40), targetDate: clock.day(-5), taskTotal: 2, taskDone: 2)
                ],
                tasks: [
                    TaskRecord(id: UUID(), milestoneID: m6, title: "列出今年做成的事",
                               status: .completed, estimatedMinutes: 30, startAt: clock.day(-8), dueAt: clock.day(-8),
                               completedAt: clock.day(-8), timestamps: StatusTimestamps(completedAt: clock.day(-8))),
                    TaskRecord(id: UUID(), milestoneID: m6, title: "写完复盘正文",
                               status: .completed, estimatedMinutes: 45, startAt: clock.day(-5), dueAt: clock.day(-5),
                               completedAt: clock.day(-5), timestamps: StatusTimestamps(completedAt: clock.day(-5)))
                ],
                memories: [],
                activity: .init(last30dCount: 2, caption: "在结束前集中做了两次")
            ),
            GoalRecord(
                id: instrument, rank: 5, title: "学一门乐器",
                domainName: "精神生活", domainColor: .mauve,
                status: .abandoned, brief: "本来想学尤克里里。",
                motivation: "当时每天练 10 分钟坚持了两周，后来通勤时间变长了。",
                expectedOutcome: nil,
                startDate: clock.day(-160), targetDate: nil,
                lastActivityAt: clock.day(-140), createdAt: clock.day(-160),
                timestamps: StatusTimestamps(abandonedAt: clock.day(-140)),
                milestones: [
                    MilestoneRecord(id: m7, title: "把四首曲子弹熟", status: .skipped,
                                    startDate: clock.day(-160), targetDate: clock.day(-100), taskTotal: 4, taskDone: 1)
                ],
                tasks: [
                    TaskRecord(id: UUID(), milestoneID: m7, title: "练 C 调和弦转换",
                               status: .abandoned, estimatedMinutes: 10, startAt: clock.day(-150), dueAt: clock.day(-145),
                               completedAt: nil, timestamps: StatusTimestamps(abandonedAt: clock.day(-140)))
                ],
                memories: [
                    MemoryRecordDTO(id: UUID(), memoryType: .lifeChange,
                                    content: "通勤变长之后，动手类的练习最容易断", confidence: 0.55,
                                    validUntil: nil,
                                    evidence: .init(eventIDs: [UUID()], computation: "来自一次放弃时的自述"))
                ],
                activity: .init(last30dCount: 0, caption: "这段时间没有记录")
            ),
            GoalRecord(
                id: report, rank: 6, title: "把周报写顺",
                domainName: "学习成长", domainColor: .sage,
                status: .planning, brief: "还没想清楚要解决什么问题。",
                motivation: nil, expectedOutcome: nil,
                startDate: nil, targetDate: nil,
                lastActivityAt: clock.day(-1), createdAt: clock.day(-3),
                timestamps: .empty,
                milestones: [
                    MilestoneRecord(id: m8, title: "先看看别人怎么写", status: .pending,
                                    startDate: nil, targetDate: nil, taskTotal: 0, taskDone: 0)
                ],
                tasks: [],
                memories: [],
                activity: .init(last30dCount: 0, caption: "还没开始")
            )
        ]
    }

        static func events(clock: RelativeClock) -> [LifeEventDTO] {
        let speaking = "学习英语口语"
        let sport = "坚持运动"
        return [
            LifeEventDTO(eventID: UUID(), eventType: .actionCompleted, title: "看完 HSTU 第三课",
                         occurredAt: clock.day(-4), source: .ai, status: .pending,
                         goalTitle: speaking, durationMinutes: 80),
            LifeEventDTO(eventID: UUID(), eventType: .actionCompleted, title: "完成一段 15 分钟听力",
                         occurredAt: clock.day(-4), source: .user, status: .confirmed,
                         goalTitle: speaking, durationMinutes: 15),
            LifeEventDTO(eventID: UUID(), eventType: .statusChange, title: "「\(sport)」缺少最近两周的记录",
                         occurredAt: clock.day(-12), source: .system, status: .confirmed,
                         goalTitle: sport, durationMinutes: nil),
            LifeEventDTO(eventID: UUID(), eventType: .motivationChange, title: "放弃了「\(sport)」的原话：太耗时间",
                         occurredAt: clock.day(-20), source: .user, status: .confirmed,
                         goalTitle: sport, durationMinutes: nil)
        ]
    }
}

struct RelativeClock {
    let now: Date
    func day(_ offset: Int) -> Date {
        now.addingTimeInterval(TimeInterval(offset * 86400))
    }
}

