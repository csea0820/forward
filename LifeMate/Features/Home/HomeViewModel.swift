import Foundation
import Observation
import LifeMateKit

/// 首页状态容器。
///
/// 数据只有 `GET /v1/home` 一个来源：`display_status`、排序、是否置顶、
/// 进度条画不画全部读服务端字段。客户端不比较时间戳、不调 `DisplayStatusRule`、
/// 不自己推断逾期（原型首页「数据契约」红线）。
@MainActor
@Observable
final class HomeViewModel {

    let backend: LifeMateBackend

    // MARK: - 页面态
    //
    // 状态矩阵（验收清单）逐条落到下面的标志位上：
    // 常规 / 全新用户 / 全部暂停 / 有中断提醒 / 有 pending 事件 / 久未打开，
    // 外加加载态与失败态。

    private(set) var home: HomeDTO?
    private(set) var isLoading = false
    private(set) var errorMessage: String?
    private(set) var canRetry = true

    /// 写操作（A4 确认、A5 保存、A6 流转）的回执，nil 表示没有。
    var actionMessage: String?

    /// A4 确认 / 拒绝的本地覆盖。协议暂无 `PATCH /v1/life_events/{id}`，
    /// 先在内存改写服务端下发的 `status`，再重拉整包给副标题与 last_activity 同步的机会。
    private var eventOverrides: [UUID: LifeEventStatus] = [:]

    /// A2「暂时不提醒」= 该 goal 的 `mute_until = +7d`。同样缺端点，
    /// 先按 `goal_id` 落本地 7 天，不是只隐藏这一次。
    private var muteUntil: [UUID: Date]

    /// 「久未打开」：距上次打开 > 14 天时置顶一条「回来看看」卡。
    private(set) var showsWelcomeBack = false

    private static let muteKey = "lm.home.companion.mute_until"
    private static let lastOpenedKey = "lm.home.last_opened_at"
    private static let idleThresholdDays = 14

    /// 单主会话，首页的写入都挂在它上面。
    private let conversationID = UUID()

    init(backend: LifeMateBackend, now: Date = Date()) {
        self.backend = backend
        self.muteUntil = Self.restoreMutes(now: now)
        if let last = UserDefaults.standard.object(forKey: Self.lastOpenedKey) as? TimeInterval,
           last > 0 {
            let gap = Calendar.current.dateComponents([.day],
                                                     from: Date(timeIntervalSince1970: last),
                                                     to: now).day ?? 0
            showsWelcomeBack = gap > Self.idleThresholdDays
        }
    }

    // MARK: - 派生数据

    /// 加载态与失败态读到的兜底包，视图因此不必到处解包。
    var dto: HomeDTO {
        home ?? HomeDTO(greeting: .init(templateID: "morning_1", subtitle: ""),
                        companion: nil,
                        focusGoals: [],
                        recentEvents: [])
    }

    var greeting: HomeDTO.Greeting { dto.greeting }

    /// A3 焦点目标，顺序由服务端给（needs_recovery → priority → last_activity）。
    var focusGoals: [HomeDTO.FocusGoal] { dto.focusGoals }

    /// A4 时间线：被拒绝的事件从时间线移除，其余保持服务端给的顺序。
    var recentEvents: [LifeEventDTO] {
        dto.recentEvents.filter { effectiveStatus(of: $0) != .rejected }
    }

    /// A2 卡片。无 pending 卡片或被静音时整块不渲染，不留空位。
    var companion: HomeDTO.ProactiveCard? {
        guard let card = dto.companion else { return nil }
        if let until = muteUntil[card.goalID], until > Date() { return nil }
        return card
    }

    /// 全新用户：`goals` 为空 → A8 提问卡 + A9 两个空态。
    var isNewcomer: Bool { focusGoals.isEmpty && recentEvents.isEmpty }

    /// 全部暂停：A3 标题改为「暂停中的目标」，进度条全部隐藏。
    var isAllPaused: Bool {
        !focusGoals.isEmpty && focusGoals.allSatisfy { $0.displayStatus == .paused }
    }

    func effectiveStatus(of event: LifeEventDTO) -> LifeEventStatus {
        eventOverrides[event.eventID] ?? event.status
    }

    // MARK: - 读取

    /// 首屏与下拉刷新共用。已有数据时不回到 loading 态，避免整页跳动。
    func load() async {
        if home == nil { isLoading = true }
        errorMessage = nil
        do {
            home = try await backend.fetchHome()
            markOpened()
        } catch let error as BackendError {
            let user = BackendUserMessage(error)
            errorMessage = user.text
            canRetry = user.canRetry
        } catch {
            let user = BackendUserMessage(.decoding(underlying: error.localizedDescription))
            errorMessage = user.text
            canRetry = user.canRetry
        }
        isLoading = false
    }

    // MARK: - 写入

    /// A4「确实是这样」/「不是我说的」。
    func resolve(_ event: LifeEventDTO, to status: LifeEventStatus) async {
        eventOverrides[event.eventID] = status
        await load()
    }

    /// A2「暂时不提醒」。
    func muteCompanion(for goalID: UUID, now: Date = Date()) {
        let until = now.addingTimeInterval(7 * 24 * 3600)
        muteUntil[goalID] = until
        persistMutes()
        actionMessage = "七天内不再提醒这件事，别的提醒不受影响。"
    }

    func dismissWelcomeBack() {
        showsWelcomeBack = false
        markOpened()
    }

    /// A6 的状态边，走 `POST /v1/goals/{id}/status`，服务端做权威校验。
    func transition(_ goal: HomeDTO.FocusGoal, to status: GoalStatus) async {
        do {
            _ = try await backend.transitionGoal(id: goal.goalID, to: status)
            await load()
        } catch let error as BackendError {
            actionMessage = BackendUserMessage(error).text
        } catch {
            actionMessage = BackendUserMessage(.decoding(underlying: error.localizedDescription)).text
        }
    }

    /// A5 保存。写库只有一条路径（草案 → 确认 → 服务端事务）：
    /// 先 `sendChat` 拿草案，再用 `commitDraft` 带上「关联目标 / 投入时长」覆盖字段落库。
    /// 「不关联」这条协议暂无 goal-free 的写入端点，因此不假装成功。
    func saveRecord(goalID: UUID?, note: String, minutes: Int?) async -> Bool {
        let text = note.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else {
            actionMessage = "写下做了什么，才能记下来。"
            return false
        }
        guard let goalID else {
            actionMessage = "不关联的记录暂时还不能落库，先选一个目标，或者到对话里说给我听。"
            return false
        }

        var draft: DraftCardDTO?
        var streamError: BackendError?
        for await event in backend.sendChat(text: "我做了：\(text)",
                                            conversationID: conversationID,
                                            currentFocusGoalID: goalID,
                                            clientMessageID: UUID()) {
            switch event {
            case .cardDraft(let card): draft = card
            case .error(let error): streamError = error
            default: break
            }
        }
        if let streamError {
            actionMessage = BackendUserMessage(streamError).text
            return false
        }
        guard let draft else {
            actionMessage = BackendUserMessage(.unsupportedIntent("")).text
            return false
        }

        var fields: [String: DraftValue] = ["goal_id": .uuid(goalID)]
        if let minutes { fields["duration_minutes"] = .int(minutes) }
        do {
            _ = try await backend.commitDraft(draftID: draft.draftID, decision: .confirm, fields: fields)
            await load()
            return true
        } catch let error as BackendError {
            actionMessage = BackendUserMessage(error).text
            return false
        } catch {
            actionMessage = BackendUserMessage(.decoding(underlying: error.localizedDescription)).text
            return false
        }
    }

    // MARK: - 静音持久化

    private static func restoreMutes(now: Date) -> [UUID: Date] {
        guard let stored = UserDefaults.standard.dictionary(forKey: muteKey) as? [String: Double]
        else { return [:] }
        var result: [UUID: Date] = [:]
        for (key, value) in stored {
            guard let id = UUID(uuidString: key) else { continue }
            let until = Date(timeIntervalSince1970: value)
            if until > now { result[id] = until }
        }
        return result
    }

    private func persistMutes() {
        let payload = Dictionary(uniqueKeysWithValues: muteUntil.map {
            ($0.key.uuidString, $0.value.timeIntervalSince1970)
        })
        UserDefaults.standard.set(payload, forKey: Self.muteKey)
    }

    private func markOpened(now: Date = Date()) {
        UserDefaults.standard.set(now.timeIntervalSince1970, forKey: Self.lastOpenedKey)
    }
}
