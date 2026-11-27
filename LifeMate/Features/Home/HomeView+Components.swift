import SwiftUI
import LifeMateKit

// MARK: - 文案与时距格式化
//
// 这里只做「把服务端给的日期念成人话」，不做状态判定：
// 逾期、是否置顶、是否待恢复一律读 DTO 的 `display_status`，不调 `DisplayStatusRule`。

enum HomeFormat {

    /// A1 问候语模板池。原型 A1 规范：按时段取模板，池子写死在客户端，
    /// 只允许「慢慢来 / 先做一件小事」这类无压力表达。
    static func greetingLine(templateID: String, firstDay: Bool, now: Date = Date()) -> String {
        let band = bandName(of: templateID, now: now)
        let pool = ["今天也慢慢来。", "先做一件小事就够了。", "不用赶，一次一件。"]
        let tail = firstDay ? "很高兴见到你。" : pool[poolIndex(of: templateID) % pool.count]
        return "\(band)，\n\(tail)"
    }

    private static func bandName(of templateID: String, now: Date) -> String {
        switch templateID.split(separator: "_").first.map(String.init) {
        case "morning":   return "早上好"
        case "afternoon": return "下午好"
        case "evening":   return "晚上好"
        default:
            let hour = Calendar.current.component(.hour, from: now)
            if hour < 12 { return "早上好" }
            if hour < 18 { return "下午好" }
            return "晚上好"
        }
    }

    private static func poolIndex(of templateID: String) -> Int {
        Int(templateID.split(separator: "_").last.map(String.init) ?? "") ?? 0
    }

    static func dayGap(_ date: Date, now: Date = Date()) -> Int {
        max(0, Calendar.current.dateComponents([.day], from: date, to: now).day ?? 0)
    }

    /// A3 的 last_activity 行。中断场景只陈述事实 + 最小行动，不写「你落后了」。
    static func lastActivityCaption(for date: Date,
                                    status: GoalStatus,
                                    now: Date = Date()) -> String {
        let gap = dayGap(date, now: now)
        if status == .needsRecovery {
            return gap <= 0 ? "今天记录过" : "已经 \(gap) 天没有记录"
        }
        switch gap {
        case 0: return "今天记录过"
        case 1: return "昨天记录过"
        default: return "上次行动 \(gap) 天前"
        }
    }

    /// A6 副标题里的空闲天数。
    static func idleCaption(for date: Date, now: Date = Date()) -> String {
        let gap = dayGap(date, now: now)
        return gap <= 0 ? "今天有记录" : "\(gap) 天没有记录"
    }

    /// A4 / A3 的相对日期。
    static func dateCaption(_ date: Date, now: Date = Date()) -> String {
        switch dayGap(date, now: now) {
        case 0: return "今天"
        case 1: return "昨天"
        default: return "\(dayGap(date, now: now)) 天前"
        }
    }

    /// A3 的下一步建议。没有任务时取接口兜底文案，不自己造阶段名。
    static func nextStepCaption(for goal: HomeDTO.FocusGoal) -> String {
        guard let next = goal.nextTask else { return "下一步：和 LifeMate 聊聊" }
        return "下一步：\(next.title)"
    }

    static func percent(_ value: Double) -> Int {
        Int((min(max(value, 0), 1) * 100).rounded())
    }

    /// A2 溯源行的 `memory:{type} · conf {0.xx}`。
    static func provenanceCaption(_ provenance: HomeDTO.ProactiveCard.Provenance) -> String {
        "memory:\(provenance.memoryType.wireValue) · conf \(String(format: "%.2f", provenance.confidence))"
    }

    static func memoryTypeLabel(_ type: MemoryType) -> String {
        switch type {
        case .behavioral:  return "行为偏好"
        case .goalContext: return "目标上下文"
        case .lifeChange:  return "生活变化"
        case .preference:  return "个人偏好"
        case .unknown(let raw): return raw
        }
    }

    /// A4 来源标签。pending 与已确认的 AI 抽取分开写，AI 抽取永远标出来。
    static func sourceCaption(source: LifeEventSource, status: LifeEventStatus) -> String {
        switch (source, status) {
        case (.ai, .pending): return "AI 抽取 · 待确认"
        case (.ai, _): return "AI 抽取 · 已确认"
        case (.user, _): return "你记录"
        case (.system, _): return "系统记录"
        }
    }
}

// MARK: - 基础容器

/// 与 `LMCard` 同一套 token 的卡片面，只用于原型里内边距不是 20 的两处
/// （A3 是 `2px 18px`、A6 内层是 `4px 16px`）。圆角、描边、阴影保持一致。
struct HomeSurface<Content: View>: View {
    var horizontal: CGFloat = LM.Metric.pad
    var vertical: CGFloat = LM.Metric.pad
    var background: AnyShapeStyle = AnyShapeStyle(LM.Color.card)
    @ViewBuilder var content: Content

    var body: some View {
        content
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, horizontal)
            .padding(.vertical, vertical)
            .background(background, in: RoundedRectangle(cornerRadius: LM.Metric.cardRadius, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: LM.Metric.cardRadius, style: .continuous)
                .strokeBorder(LM.Color.line, lineWidth: 1))
            .shadow(color: LM.Shadow.card, radius: 12, x: 0, y: 8)
    }
}

/// 卡片内的 1px 分隔线，对应原型 `.divider` 与 `.grow` 的 border-bottom。
struct HomeRule: View {
    var spacing: CGFloat = 0

    var body: some View {
        Rectangle()
            .fill(LM.Color.line)
            .frame(height: 1)
            .padding(.vertical, spacing)
            .accessibilityHidden(true)
    }
}

/// 骨架块。
struct HomeSkeleton: View {
    let width: CGFloat
    let height: CGFloat

    var body: some View {
        RoundedRectangle(cornerRadius: 6, style: .continuous)
            .fill(LM.Color.neutralSoft)
            .frame(width: width, height: height)
            .accessibilityHidden(true)
    }
}

/// 小号按钮，对应原型 `.btn.sm` / `.btn.ghost.sm`。
/// LMButton 只提供默认尺寸，A2 / A4 的动作行是小号，这里按同一套 token 复刻，不改设计系统。
struct HomeSmallButton: View {
    let title: String
    var style: LMButtonStyle = .secondary
    var stretches = true
    var isDisabled = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(LM.Font.meta.weight(style == .primary ? .medium : .regular))
                .foregroundStyle(foreground)
                .padding(.horizontal, style == .ghost ? 10 : 12)
                .padding(.vertical, 7)
                .frame(maxWidth: stretches ? .infinity : nil)
                .background(background, in: RoundedRectangle(cornerRadius: LM.Metric.buttonRadius, style: .continuous))
                .overlay(borders)
        }
        .buttonStyle(.plain)
        .disabled(isDisabled)
        .opacity(isDisabled ? 0.45 : 1)
        .accessibilityLabel(title)
    }

    private var foreground: AnyShapeStyle {
        AnyShapeStyle(style == .primary ? LM.Color.card : LM.Color.ink2)
    }

    private var background: AnyShapeStyle {
        AnyShapeStyle(style == .primary ? LM.Color.sage : LM.Color.card)
    }

    @ViewBuilder private var borders: some View {
        switch style {
        case .primary:
            RoundedRectangle(cornerRadius: LM.Metric.buttonRadius, style: .continuous)
                .strokeBorder(LM.Color.sage, lineWidth: 1)
        case .secondary:
            RoundedRectangle(cornerRadius: LM.Metric.buttonRadius, style: .continuous)
                .strokeBorder(LM.Color.line2, lineWidth: 1)
        case .quiet, .ghost:
            Color.clear
        }
    }
}

/// 记录面板里的可选项 chip，对应原型 `.chip` / `.chip.on`。
struct HomeChoiceChip: View {
    let title: String
    let isOn: Bool
    let hint: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(LM.Font.meta)
                .foregroundStyle(isOn ? LM.Color.card : LM.Color.ink2)
                .padding(.horizontal, 11)
                .padding(.vertical, 6)
                .background(isOn ? LM.Color.sage : LM.Color.card, in: Capsule())
                .overlay(Capsule().strokeBorder(isOn ? LM.Color.sage : LM.Color.line2, lineWidth: 1))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(hint)
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }
}

/// 无圆点的来源标签。带圆点的状态标签必须走 `StatusChip`。
struct HomePlainTag: View {
    let text: String
    var token: StatusColor = .neutral

    var body: some View {
        Text(text)
            .font(LM.Font.tag)
            .foregroundStyle(LM.Color.resolve(token))
            .padding(.horizontal, 9)
            .padding(.vertical, 3)
            .background(LM.Color.resolveSoft(token), in: Capsule())
            .accessibilityLabel("来源：\(text)")
    }
}

/// A3 进度条。填充色用领域色，轨道用中性色。
struct HomeProgressTrack: View {
    let value: Double
    let fill: SwiftUI.Color

    var body: some View {
        GeometryReader { proxy in
            ZStack(alignment: .leading) {
                Capsule().fill(LM.Color.neutralSoft)
                Capsule()
                    .fill(fill)
                    .frame(width: max(6, proxy.size.width * CGFloat(min(max(value, 0), 1))))
            }
        }
        .frame(height: 4)
        .accessibilityLabel("阶段进度 \(HomeFormat.percent(value))%")
    }
}

// MARK: - A1 顶部区域

/// A1 问候语 + 服务端副标题 + 头像（SettingsLink）。
struct HomeGreetingSection: View {
    let greeting: HomeDTO.Greeting
    let isEmpty: Bool

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text(HomeFormat.greetingLine(templateID: greeting.templateID, firstDay: isEmpty))
                    .font(LM.Font.greet)
                    .foregroundStyle(LM.Color.ink)
                    .fixedSize(horizontal: false, vertical: true)
                // 副标题是唯一由服务端计算的动态句，客户端照原样渲染。
                if !greeting.subtitle.isEmpty {
                    Text(greeting.subtitle)
                        .font(LM.Font.sub)
                        .foregroundStyle(LM.Color.ink2)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(.bottom, 16)

            Spacer(minLength: 8)

            // 原型这里用 `SettingsLink`，但那个只能打开系统设置页，
            // 而模型服务与本地数据都在 App 内管理，所以指向自己的设置路由。
            NavigationLink(value: Route.settings) {
                Text("我")
                    .font(LM.Font.sub.weight(.medium))
                    .foregroundStyle(LM.Color.card)
                    .frame(width: 34, height: 34)
                    .background(LinearGradient(colors: [LM.Color.sageSoft, LM.Color.sage],
                                               startPoint: .top,
                                               endPoint: .bottom), in: Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("打开设置")
        }
    }
}

/// 状态矩阵·久未打开。措辞走最小行动，不出现天数与计数。
struct HomeWelcomeBackCard: View {
    let onDismiss: () -> Void

    var body: some View {
        HomeSurface(horizontal: 20, vertical: 18) {
            VStack(alignment: .leading, spacing: 9) {
                StatusChip("回来看看", .sage)
                Text("隔了一阵没打开，之前记下来的东西都还在。今天先做一件五分钟以内的事情就好。")
                    .font(LM.Font.quote)
                    .foregroundStyle(LM.Color.ink)
                    .lineSpacing(6)
                HStack(spacing: 8) {
                    HomeSmallButton(title: "知道了", style: .ghost, stretches: false, action: onDismiss)
                    Spacer(minLength: 0)
                }
            }
        }
    }
}

// MARK: - A2 AI 陪伴卡片

struct HomeCompanionCard: View {
    let card: HomeDTO.ProactiveCard
    let onTalk: () -> Void
    let onAdjust: () -> Void
    let onMute: () -> Void

    var body: some View {
        HomeSurface(horizontal: 20, vertical: 20, background: AnyShapeStyle(gradient)) {
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 8) {
                    StatusChip("基于真实记忆", .amber)
                        .accessibilityLabel("依据：\(HomeFormat.memoryTypeLabel(card.provenance.memoryType))")
                    Text(HomeFormat.provenanceCaption(card.provenance))
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(LM.Color.ink3)
                    Spacer(minLength: 0)
                }

                // 服务端给的是整段文本，按换行拆成「主张句 + 最小行动」两段排版。
                ForEach(Array(paragraphs.enumerated()), id: \.offset) { index, paragraph in
                    Text(paragraph)
                        .font(index == 0 ? LM.Font.quote : LM.Font.body)
                        .foregroundStyle(index == 0 ? LM.Color.ink : LM.Color.ink2)
                        .lineSpacing(index == 0 ? 6 : 5)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.top, index == 0 ? 11 : 9)
                }

                HStack(spacing: 8) {
                    HomeSmallButton(title: "聊聊这件事", style: .primary, action: onTalk)
                    HomeSmallButton(title: "调整计划", style: .secondary, action: onAdjust)
                    HomeSmallButton(title: "暂时不提醒", style: .ghost, action: onMute)
                }
                .padding(.top, 14)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("LifeMate 想对你说")
    }

    /// 原型 `160deg, #fff 40%, amber-soft 260%`：右下角淡淡一层琥珀。
    private var gradient: LinearGradient {
        LinearGradient(colors: [LM.Color.card, LM.Color.amberSoft.opacity(0.45)],
                       startPoint: .center,
                       endPoint: .bottomTrailing)
    }

    private var paragraphs: [String] {
        let parts = card.text.split(separator: "\n", omittingEmptySubsequences: true).map(String.init)
        return parts.isEmpty ? [card.text] : parts
    }
}

// MARK: - 区块标题

enum HomeHeaderDestination {
    case growth
}

/// `.sec-header`：标题 + 可选说明句 + 右侧入口。
struct HomeSectionHeader: View {
    let title: String
    var note: String? = nil
    let trailingTitle: String
    var trailing: HomeHeaderDestination?

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(title)
                    .font(LM.Font.sub.weight(.medium))
                    .foregroundStyle(LM.Color.ink2)
                Spacer(minLength: 4)
                // TODO(route): `Route` 暂无 goals 分支，「全部 ›」先做成不可点的提示文字。
                if let trailing {
                    NavigationLink(value: route(for: trailing)) {
                        Text(trailingTitle)
                            .font(LM.Font.sub)
                            .foregroundStyle(LM.Color.ink3)
                    }
                } else {
                    Text(trailingTitle)
                        .font(LM.Font.sub)
                        .foregroundStyle(LM.Color.ink3)
                        .accessibilityLabel("\(trailingTitle)在底部「目标」页")
                }
            }
            if let note {
                Text(note)
                    .font(LM.Font.meta)
                    .foregroundStyle(LM.Color.ink3)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.bottom, 11)
        .padding(.horizontal, 2)
        .accessibilityElement(children: .contain)
    }

    private func route(for destination: HomeHeaderDestination) -> Route {
        switch destination {
        case .growth: return .growth
        }
    }
}

// MARK: - A3 焦点目标行

struct HomeGoalRow: View {
    let goal: HomeDTO.FocusGoal
    var hidesProgress = false
    let onMenu: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 0) {
            NavigationLink(value: Route.goalDetail(goal.goalID)) {
                HStack(alignment: .top, spacing: 11) {
                    RoundedRectangle(cornerRadius: 2, style: .continuous)
                        .fill(barColor)
                        .frame(width: 3)
                        .padding(.vertical, 2)
                        .accessibilityHidden(true)
                    details
                }
                .padding(.vertical, 13)
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            Button(action: onMenu) {
                Image(systemName: "ellipsis")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(LM.Color.ink3)
                    .frame(width: 26, height: 26)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .padding(.top, 14)
            .accessibilityLabel("打开「\(goal.title)」的快捷菜单")
        }
    }

    private var details: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 7) {
                Text(goal.title)
                    .font(LM.Font.cardTitle)
                    .foregroundStyle(LM.Color.ink)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                goal.displayStatus.chip
                Spacer(minLength: 4)
            }

            if !goal.milestoneCaption.isEmpty {
                Text(goal.milestoneCaption)
                    .font(LM.Font.meta)
                    .foregroundStyle(LM.Color.ink3)
            }

            HStack(spacing: 6) {
                Text(HomeFormat.lastActivityCaption(for: goal.lastActivityAt, status: goal.displayStatus))
                    .foregroundStyle(LM.Color.ink2)
                Text("·").foregroundStyle(LM.Color.line2)
                Text(HomeFormat.nextStepCaption(for: goal))
                    .font(LM.Font.meta.weight(.medium))
                    .foregroundStyle(accent)
                // 首页唯一的逾期信息：只借用接口的展示态标签，中性琥珀，不带计数。
                if goal.nextTask?.displayStatus == .overdue {
                    goal.nextTask!.displayStatus.chip
                }
                Spacer(minLength: 0)
            }
            .font(LM.Font.meta)
            .lineSpacing(2)
            .fixedSize(horizontal: false, vertical: true)

            // 全部暂停态隐藏进度条；进度为 0 时也不画，避免制造压力。
            if !hidesProgress && goal.progress > 0 {
                HomeProgressTrack(value: goal.progress, fill: domainColor)
                    .padding(.top, 7)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// 状态色优先于领域色：待恢复用中性琥珀，不用领域蓝。
    private var barColor: SwiftUI.Color {
        goal.displayStatus == .needsRecovery ? LM.Color.amberBar : domainColor
    }

    private var domainColor: SwiftUI.Color {
        LM.Color.resolve(goal.domainColor)
    }

    private var accent: SwiftUI.Color {
        LM.Color.resolve(goal.displayStatus.colorToken)
    }
}

// MARK: - A4 时间线行

struct HomeEventRow: View {
    let event: LifeEventDTO
    let status: LifeEventStatus
    let barColor: SwiftUI.Color
    let onConfirm: () -> Void
    let onReject: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 11) {
            RoundedRectangle(cornerRadius: 2, style: .continuous)
                .fill(barColor)
                .frame(width: 3)
                .padding(.vertical, 2)
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 3) {
                Text(event.title)
                    .font(LM.Font.body.weight(.medium))
                    .foregroundStyle(LM.Color.ink)
                    .fixedSize(horizontal: false, vertical: true)

                HStack(spacing: 7) {
                    Text(event.goalTitle ?? (event.source == .ai ? "来自对话" : "日常记录"))
                    Text("·").foregroundStyle(LM.Color.line2)
                    Text(HomeFormat.dateCaption(event.occurredAt))
                }
                .font(LM.Font.meta)
                .foregroundStyle(LM.Color.ink3)

                HomePlainTag(text: HomeFormat.sourceCaption(source: event.source, status: status),
                             token: event.source == .ai ? .amber : .neutral)
                    .padding(.top, 5)

                if status == .pending {
                    confirmBar
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.vertical, 13)
    }

    /// A4 待确认条：只有 pending 才出现，两个动作直接落 confirmed / rejected。
    private var confirmBar: some View {
        HStack(spacing: 8) {
            HomeSmallButton(title: "确实是这样", style: .primary, stretches: false, action: onConfirm)
            HomeSmallButton(title: "不是我说的", style: .secondary, stretches: false, action: onReject)
            Spacer(minLength: 0)
        }
        .padding(10)
        .background(LM.Color.neutralSoft, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .padding(.top, 9)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("待确认的抽取结果，来自对话")
    }
}

// MARK: - A8 全新用户

struct HomeNewcomerCard: View {
    let onTalk: () -> Void

    var body: some View {
        LMCard {
            VStack(alignment: .leading, spacing: 0) {
                StatusChip("先聊聊", .slateblue)
                Text("最近有什么事情，在你心里反复出现？")
                    .font(LM.Font.quote)
                    .foregroundStyle(LM.Color.ink)
                    .lineSpacing(6)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 11)
                Text("不用先想好目标。说一件这周真的发生过的事就行。")
                    .font(LM.Font.sub)
                    .foregroundStyle(LM.Color.ink3)
                    .lineSpacing(3)
                    .padding(.top, 8)
                LMButton(title: "和 LifeMate 聊聊", style: .primary, fullWidth: true, action: onTalk)
                    .padding(.top, 14)
                    .accessibilityLabel("和 LifeMate 聊聊，带着上下文进入对话")
            }
        }
    }
}

// MARK: - A9 空态

/// 空态文案规避「你还没有…」句式（原型 1263 行自查）。
struct HomeEmptyGoalsCard: View {
    var body: some View {
        HomeSurface(vertical: 34) {
            VStack(alignment: .center, spacing: 6) {
                Text("现在还没有开始的目标。")
                    .font(LM.Font.body)
                    .foregroundStyle(LM.Color.ink2)
                Text("不着急，想到再开始也来得及。")
                    .font(LM.Font.sub)
                    .foregroundStyle(LM.Color.ink3)
            }
            .frame(maxWidth: .infinity)
        }
    }
}

struct HomeEmptyRecentCard: View {
    let onRecord: () -> Void
    /// 有目标才允许记录；无目标时按钮置灰而非隐藏（原型 A9 规范）。
    var canRecord: Bool = true

    var body: some View {
        HomeSurface(vertical: 28) {
            VStack(spacing: 12) {
                VStack(spacing: 5) {
                    Text("还没有记录。")
                        .font(LM.Font.body)
                        .foregroundStyle(LM.Color.ink2)
                    Text("先记一件发生过的小事，比定一个完美计划有用。")
                        .font(LM.Font.sub)
                        .foregroundStyle(LM.Color.ink3)
                        .multilineTextAlignment(.center)
                }
                HomeSmallButton(title: "记录一件事", style: .ghost, isDisabled: !canRecord, action: onRecord)
                    .accessibilityLabel(canRecord
                                        ? "记录一件事，打开记录面板"
                                        : "记录一件事，需要先有一个进行中的目标")
            }
            .frame(maxWidth: .infinity)
        }
    }
}

// MARK: - A5 记录入口浮层

struct HomeRecordSheet: View {
    /// 关联目标选项，`.none` 对应原型的「不关联」。
    enum Target: Hashable {
        case goal(UUID)
        case none
    }

    private struct Duration {
        let title: String
        let minutes: Int?
    }

    @Environment(\.dismiss) private var dismiss
    let goals: [HomeDTO.FocusGoal]
    /// 返回是否落库成功。
    let onSave: (UUID?, String, Int?) async -> Bool

    @State private var target: Target
    @State private var note = ""
    @State private var minutes: Int? = 15
    @State private var saving = false

    private let durations: [Duration] = [
        .init(title: "5 分钟", minutes: 5),
        .init(title: "15 分钟", minutes: 15),
        .init(title: "30 分钟", minutes: 30),
        .init(title: "1 小时", minutes: 60),
        .init(title: "记不清", minutes: nil)
    ]

    init(goals: [HomeDTO.FocusGoal],
         onSave: @escaping (UUID?, String, Int?) async -> Bool) {
        self.goals = goals
        self.onSave = onSave
        _target = State(initialValue: goals.first.map { .goal($0.goalID) } ?? .none)
    }

    var body: some View {
        ScrollView(showsIndicators: false) {
            VStack(alignment: .leading, spacing: 0) {
                Text("记录一件事")
                    .font(LM.Font.navTitle)
                    .foregroundStyle(LM.Color.ink)
                    .padding(.top, 6)

                Text("只记录真实发生的事，不补录就不写。")
                    .font(LM.Font.sub)
                    .foregroundStyle(LM.Color.ink3)
                    .padding(.top, 4)

                group(title: "关联目标") {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 7) {
                            ForEach(goals) { goal in
                                HomeChoiceChip(title: goal.title,
                                               isOn: target == .goal(goal.goalID),
                                               hint: "关联目标 \(goal.title)") {
                                    target = .goal(goal.goalID)
                                }
                            }
                            HomeChoiceChip(title: "不关联",
                                           isOn: target == .none,
                                           hint: "不关联任何目标") {
                                target = .none
                            }
                        }
                        .padding(.vertical, 2)
                    }
                }

                group(title: "做了什么") {
                    ZStack(alignment: .topLeading, content: {
                        RoundedRectangle(cornerRadius: 18, style: .continuous)
                            .fill(LM.Color.bg)
                            .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous)
                                .strokeBorder(LM.Color.line2, lineWidth: 1))
                        if note.isEmpty {
                            Text("例：今天听了 10 分钟听力，中途走神了两次。")
                                .font(LM.Font.body)
                                .foregroundStyle(LM.Color.ink3)
                                .padding(.horizontal, 14)
                                .padding(.vertical, 12)
                        }
                        TextEditor(text: $note)
                            .font(LM.Font.body)
                            .foregroundStyle(LM.Color.ink)
                            .scrollContentBackground(.hidden)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 6)
                            .frame(minHeight: 64)
                            .accessibilityLabel("做了什么")
                    })
                    .frame(minHeight: 78)
                }

                group(title: "投入时长") {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 7) {
                            ForEach(durations, id: \.title) { item in
                                HomeChoiceChip(title: item.title,
                                               isOn: minutes == item.minutes,
                                               hint: "投入时长 \(item.title)") {
                                    minutes = item.minutes
                                }
                            }
                        }
                        .padding(.vertical, 2)
                    }
                }

                HStack(spacing: 8) {
                    LMButton(title: saving ? "保存中…" : "保存", style: .secondary) { submit(close: false) }
                        .frame(maxWidth: .infinity)
                    LMButton(title: "保存并关闭", style: .primary) { submit(close: true) }
                        .frame(maxWidth: .infinity)
                }
                .padding(.top, 18)
                .disabled(saving)
                .opacity(saving ? 0.6 : 1)
            }
            .padding(.horizontal, 20)
            .padding(.bottom, 28)
        }
    }

    private func group<Content: View>(title: String,
                                      @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            Text(title)
                .font(LM.Font.sub.weight(.medium))
                .foregroundStyle(LM.Color.ink3)
            content()
        }
        .padding(.top, 15)
    }

    private func submit(close: Bool) {
        guard !saving else { return }
        saving = true
        let goalID: UUID?
        switch target {
        case .goal(let id): goalID = id
        case .none: goalID = nil
        }
        let text = note
        let duration = minutes
        Task {
            let ok = await onSave(goalID, text, duration)
            saving = false
            if ok {
                note = ""
                if close { dismiss() }
            }
        }
    }
}

// MARK: - A6 目标行长按快捷菜单

struct HomeGoalQuickMenu: View {
    @Environment(\.dismiss) private var dismiss
    let goal: HomeDTO.FocusGoal
    let onTransition: (GoalStatus) -> Void
    let onAdjust: () -> Void
    let onTalk: () -> Void
    let onAbandon: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(goal.title)
                .font(LM.Font.navTitle)
                .foregroundStyle(LM.Color.ink)
                .padding(.top, 6)

            Text(subtitle)
                .font(LM.Font.sub)
                .foregroundStyle(LM.Color.ink3)
                .padding(.top, 4)

            HomeSurface(horizontal: 16, vertical: 4) {
                VStack(spacing: 0) {
                    ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                        Button(action: { perform(item) }) {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(item.title)
                                    .font(LM.Font.body.weight(.medium))
                                    .foregroundStyle(item.isProtected ? LM.Color.ink2 : LM.Color.ink)
                                Text(item.caption)
                                    .font(LM.Font.meta)
                                    .foregroundStyle(LM.Color.ink3)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.vertical, 13)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("\(item.title)，\(item.caption)")
                        if index < items.count - 1 { HomeRule() }
                    }
                }
            }
            .padding(.top, 14)

            LMButton(title: "取消", style: .ghost, fullWidth: true) { dismiss() }
                .padding(.top, 12)
                .accessibilityLabel("关闭快捷菜单")
        }
        .padding(.horizontal, 20)
        .padding(.bottom, 24)
    }

    private var subtitle: String {
        var parts = [goal.displayStatus.displayLabel]
        if !goal.milestoneCaption.isEmpty { parts.append(goal.milestoneCaption) }
        parts.append(HomeFormat.idleCaption(for: goal.lastActivityAt))
        return parts.joined(separator: " · ")
    }

    /// 菜单项。状态边是否出现只取 kit 的 `GoalTransitions`（客户端这份与服务端同源），
    /// 视图不再另写一套状态判断。
    private var items: [HomeMenuItem] {
        var result: [HomeMenuItem] = []
        if GoalTransitions.canTransition(goal.status, to: .active) {
            result.append(.init(kind: .transition(.active)))
        }
        result.append(.init(kind: .adjustPlan))
        result.append(.init(kind: .chat))
        if GoalTransitions.canTransition(goal.status, to: .abandoned) {
            result.append(.init(kind: .transition(.abandoned)))
        }
        return result
    }

    private func perform(_ item: HomeMenuItem) {
        switch item.kind {
        case .transition(.abandoned):
            // 放弃走二次确认，由外层弹确认框，这里不直接写状态。
            onAbandon()
        case .transition(let status):
            dismiss()
            onTransition(status)
        case .adjustPlan:
            onAdjust()
        case .chat:
            onTalk()
        }
    }
}

/// A6 的一行。标题与说明按状态边生成，不在视图里堆 if-else。
struct HomeMenuItem: Identifiable, Hashable {
    enum Kind: Hashable {
        case transition(GoalStatus)
        case adjustPlan
        case chat
    }

    let kind: Kind

    var id: Kind { kind }

    var title: String {
        switch kind {
        case .transition(.active): return "重新开始"
        case .transition(let status): return "标记为「\(status.displayLabel)」"
        case .adjustPlan: return "调整计划"
        case .chat: return "和 LifeMate 聊聊"
        }
    }

    var caption: String {
        switch kind {
        case .transition(.active): return "状态将变为「进行中」· 会记一条 status_change"
        case .transition(let status): return "状态将变为「\(status.displayLabel)」· 需要确认"
        case .adjustPlan: return "带着这个目标的上下文进对话，一次只改一件事"
        case .chat: return "先说说现在卡在哪，不催你更新"
        }
    }

    /// 结束态动作不做强调，避免红色与催促感。
    var isProtected: Bool {
        if case .transition(let status) = kind { return status == .abandoned }
        return false
    }
}
