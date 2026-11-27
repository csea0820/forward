import SwiftUI
import LifeMateKit

// 消息流里的非卡片部件。对应原型视图树 1521–1532 行：
// D2 UserBubble / D3 AssistantBubble / D6 归属确认 / D8 内联 chips /
// D11 ProvenanceLine / D12 ContextLayersCard / D14 纠正入口 / D16 主动提醒 /
// D17 离线与重发 / D18 TypingIndicator。

// MARK: - 一条消息

struct ChatMessageRow: View {
    let model: ChatViewModel
    let message: ChatMessage

    var body: some View {
        switch message.role {
        case .user:
            // D2 用户气泡（右对齐、sage 底、白字）
            ChatUserBubble(message: message, onRetry: { model.resend(messageID: message.id) })
        case .assistant:
            // 一条 AI 消息由多个 part 顺序渲染，卡片与文本天然在同一条消息内（原型 1541 行）。
            VStack(alignment: .leading, spacing: 8) {
                ForEach(message.parts) { part in
                    ChatPartView(model: model, message: message, part: part)
                }
            }
        }
    }
}

// MARK: - Part 分派

/// 一条 AI 消息里的每个部件各自成块：D3 文本、D4/D7/D10/D13 卡片、D11 依据行、
/// D12 上下文层、D14 纠正入口互不合并（原型 1526–1532 行）。
struct ChatPartView: View {
    let model: ChatViewModel
    let message: ChatMessage
    let part: ChatPart

    var body: some View {
        switch part {
        case .text(let p):
            ChatAssistantBubble(part: p,
                                timestamp: isLast ? ChatCopy.time(message.createdAt) : nil,
                                onInterruptTap: { if model.isStreaming { model.interrupt() } })
        case .attribution(let p):
            ChatAttributionMessage(part: p) { goalID in
                model.chooseAttribution(messageID: message.id, fieldKey: p.fieldKey, goalID: goalID)
            }
        case .replyChips(let p):
            ChatInlineChips(part: p) { model.send($0) }
        case .draft(let p):
            ChatDraftCard(model: model, part: p)
        case .trace(let p):
            ChatProvenanceLine(part: p, onOpen: { model.sheet = .trace(p.id) })
        case .contextLayers(let p):
            ChatContextLayersCard(part: p)
        case .correction(let p):
            ChatCorrectionNote(part: p, onCorrect: { model.sheet = .memoryFix(message.id) })
        case .receipt(let p):
            ChatWriteReceipt(part: p,
                             onOpenTrace: p.traceID.map { id in { model.sheet = .trace(id) } })
        case .proactiveStamp(let p):
            ChatProactiveStamp(model: model, message: message, part: p)
        }
    }

    private var isLast: Bool { model.messages.last?.id == message.id }
}

// MARK: - D2 / D17

struct ChatUserBubble: View {
    let message: ChatMessage
    var onRetry: () -> Void

    var body: some View {
        let text = message.parts.compactMap { part -> String? in
            if case .text(let p) = part { return p.text }
            return nil
        }.joined(separator: "\n")

        HStack(alignment: .bottom, spacing: 8) {
            Spacer(minLength: 20)
            VStack(alignment: .trailing, spacing: 5) {
                Text(text)
                    .font(LM.Font.quote)
                    .foregroundStyle(LM.Color.card)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                    .chatBubble(.trailing, fill: LM.Color.sage)
                if case .sending = message.delivery {
                    Text("发送中").font(.system(size: 10.5)).foregroundStyle(LM.Color.ink3)
                }
            }
            // D17 失败态：灰色边框 + 行尾「未送达 · 重试」，不用红色感叹号。
            if case .failed(let hint, let canRetry) = message.delivery {
                VStack(alignment: .trailing, spacing: 4) {
                    Text(hint)
                        .font(.system(size: 10.5))
                        .foregroundStyle(LM.Color.ink3)
                        .frame(maxWidth: 96, alignment: .trailing)
                    if canRetry {
                        Button("重试", action: onRetry)
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(LM.Color.sage)
                    }
                }
            }
        }
    }
}

// MARK: - D3

struct ChatAssistantBubble: View {
    let part: ChatTextPart
    var timestamp: String?
    var onInterruptTap: () -> Void

    var body: some View {
        HStack {
            VStack(alignment: .leading, spacing: 5) {
                Text(part.text)
                    .font(LM.Font.body)
                    .lineSpacing(4)
                    // D2/D3：AI 气泡最多 3 段、每段不超过 2 行，超出由服务端拆成「文本 + 卡片」。
                    .fixedSize(horizontal: false, vertical: true)
                if part.interrupted {
                    // D18 打断后已生成内容保留并标注，不整段消失。
                    Text("\(ChatCopy.interrupted) · 内容保留在这里")
                        .font(.system(size: 10.5))
                        .foregroundStyle(LM.Color.ink3)
                }
                if let timestamp {
                    Text(timestamp)
                        .font(.system(size: 10.5, design: .monospaced))
                        .foregroundStyle(LM.Color.ink3)
                        .frame(maxWidth: .infinity, alignment: .trailing)
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .chatBubble(.leading, fill: LM.Color.card, border: LM.Color.line)
            .contentShape(Rectangle())
            Spacer(minLength: 20)
        }
        // 点输入区即可打断：气泡本身只提示，不藏第二条打断路径。
        .onTapGesture(perform: onInterruptTap)
    }
}

// MARK: - D6 归属确认

/// 候选只来自 `fields[].candidates`（最多 3 个 + 「不属于任何目标」），
/// 客户端不按相似度直接落库（原型 1574 / 1589 行）。
struct ChatAttributionMessage: View {
    let part: ChatAttributionPart
    var onSelect: (UUID?) -> Void

    private var visible: [DraftFieldDTO.Candidate] { Array(part.candidates.prefix(3)) }

    private var selectedRow: Int? {
        guard let id = part.selectedID else { return nil }
        return visible.firstIndex { $0.goalID == id }
    }

    var body: some View {
        HStack {
            VStack(alignment: .leading, spacing: 9) {
                Text("这条我先不猜 —— 我不确定它属于哪个目标，帮我确认一下：")
                    .font(LM.Font.body)
                    .lineSpacing(4)
                ChatChipRow(titles: visible.map(\.title),
                            selected: selectedRow,
                            trailing: part.allowsUnrelated ? "不属于任何目标" : nil) { index in
                    // nil 或越界 = 点了「不属于任何目标」这个合法出口。
                    if let index, visible.indices.contains(index) {
                        onSelect(visible[index].goalID)
                    } else {
                        onSelect(nil)
                    }
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 11)
            .chatBubble(.leading, fill: LM.Color.card, border: LM.Color.line)
            Spacer(minLength: 20)
        }
    }
}

// MARK: - D8 内联 chips

struct ChatInlineChips: View {
    let part: ChatReplyChipsPart
    var onPick: (String) -> Void

    var body: some View {
        // chips 不是快捷键，是对当前提问的可选答复：点击等于发一句话（原型 1595 行）。
        ChatChipRow(titles: Array(part.options.prefix(4)), selected: nil, trailing: "都不对，我直接说") { index in
            if let index { onPick(part.options[index]) } else { onPick(part.options.last ?? "") }
        }
        .padding(.leading, 2)
    }
}

/// chips 行的统一外观，供 D6 / D8 复用。`selected == nil` 表示未选。
struct ChatChipRow: View {
    let titles: [String]
    let selected: Int?
    var trailing: String?
    /// 回调参数为 nil 表示点了末位兜底项。
    var onPick: (_ index: Int?) -> Void

    var body: some View {
        // 换行排布，不用横向滚动，保证「都不对」永远可见。
        FlowingChips(titles: titles, trailing: trailing, selected: selected, onPick: onPick)
    }
}

private struct FlowingChips: View {
    let titles: [String]
    let trailing: String?
    let selected: Int?
    var onPick: (Int?) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            ForEach(rows, id: \.self) { row in
                HStack(spacing: 7) {
                    ForEach(row, id: \.self) { index in
                        chip(at: index)
                    }
                    Spacer(minLength: 0)
                }
            }
        }
    }

    /// 手算两列换行：chips 最多 4 个，不需要通用的 flow layout。
    private var rows: [[Int]] {
        var all = Array(0..<titles.count)
        if trailing != nil { all.append(-1) }
        var out: [[Int]] = []
        var i = 0
        while i < all.count {
            out.append(Array(all[i..<min(i + 2, all.count)]))
            i += 2
        }
        return out
    }

    @ViewBuilder private func chip(at index: Int) -> some View {
        let title = index == -1 ? (trailing ?? "") : titles[index]
        let isOn = index == selected
        Button {
            onPick(index == -1 ? nil : index)
        } label: {
            Text(title)
                .font(LM.Font.tag)
                .foregroundStyle(isOn ? LM.Color.sage : LM.Color.ink2)
                .padding(.horizontal, 11)
                .padding(.vertical, 7)
                .background(isOn ? LM.Color.sageSoft : LM.Color.card, in: Capsule())
                .overlay(Capsule().strokeBorder(isOn ? LM.Color.sage : LM.Color.line2, lineWidth: 1))
        }
        .buttonStyle(.plain)
    }
}

// MARK: - D11 依据行 / 写入回执

/// trace（依据链）用中性排版：只有读/写计数与工具名，不出现置信度百分比。
struct ChatProvenanceLine: View {
    let part: ChatTracePart
    var onOpen: () -> Void

    var body: some View {
        HStack {
            VStack(alignment: .leading, spacing: 5) {
                Text(summary)
                    .font(.system(size: 11))
                    .foregroundStyle(LM.Color.ink3)
                if part.expanded {
                    ForEach(part.trace.items, id: \.id) { item in
                        HStack(alignment: .top, spacing: 6) {
                            Text(item.tool)
                                .font(.system(size: 10.5, design: .monospaced))
                                .foregroundStyle(LM.Color.ink2)
                            Text(item.evidence.isEmpty ? ChatEffect.read(item.effect).title
                                 : item.evidence.joined(separator: " · "))
                                .font(.system(size: 10.5))
                                .foregroundStyle(LM.Color.ink3)
                                .lineLimit(1)
                        }
                    }
                }
                Button(part.expanded ? "收起依据 ›" : "查看这次调用了哪些工具 ›", action: onOpen)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(LM.Color.sage)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(LM.Color.neutralSoft, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            Spacer(minLength: 12)
        }
    }

    private var summary: String {
        "读 \(part.trace.reads) 次 · 写 \(part.trace.writes) 次"
            + (part.trace.writes == 0 ? " · 本轮未写入" : " · 写发生在你确认之后")
    }
}

/// D11 写入回执：内容逐字来自 commit 的 `written[]`。
struct ChatWriteReceipt: View {
    let part: ChatReceiptPart
    var onOpenTrace: (() -> Void)?

    var body: some View {
        HStack {
            VStack(alignment: .leading, spacing: 7) {
                Text("已写入，下面这些行是服务端返回的原文。")
                    .font(LM.Font.sub)
                ForEach(part.rows, id: \.self) { row in
                    Text(row)
                        .font(.system(size: 10.5, design: .monospaced))
                        .foregroundStyle(LM.Color.ink3)
                }
                if let note = part.goalPatchNote {
                    Text(note)
                        .font(.system(size: 10.5, design: .monospaced))
                        .foregroundStyle(LM.Color.ink3)
                }
                if let onOpenTrace {
                    Button("查看这次调用了哪些工具 ›", action: onOpenTrace)
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(LM.Color.sage)
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 11)
            .chatBubble(.leading, fill: LM.Color.sageSoft)
            Spacer(minLength: 20)
        }
    }
}

// MARK: - D12 Context Builder 5 层

/// 只在追溯视图出现（原型 1626 行），日常对话不展示，避免把聊天变成调试面板。
struct ChatContextLayersCard: View {
    let part: ChatLayersPart

    private static let layers: [(String, String)] = [
        ("① 系统指令", "陪伴风格 / 红线 / 触达等级"),
        ("② 用户画像", "occupation · 可用时间偏好"),
        ("③ 业务数据（最高优先）", "goal + milestones + tasks"),
        ("④ 相关记忆", "behavioral · current_state"),
        ("⑤ 近期对话", "本会话消息 + 上次结论"),
    ]

    var body: some View {
        LMCard {
            ChatCardHeader("这次回复用了什么 · Context Builder 5 层")
            ForEach(Self.layers, id: \.0) { layer in
                ChatCardRow(label: layer.0, value: layer.1)
            }
            ChatCardNote("冲突时：业务数据 > Memory > 推断。记忆与记录矛盾时以记录为准，并把该条记忆降权。"
                         + "（读 \(part.reads) 次 · 写 \(part.writes) 次）")
                .padding(.top, 4)
        }
        .padding(.trailing, 24)
    }
}

// MARK: - D14 纠正入口

struct ChatCorrectionNote: View {
    let part: ChatCorrectionPart
    var onCorrect: () -> Void

    var body: some View {
        HStack {
            VStack(alignment: .leading, spacing: 6) {
                if let choice = part.choice {
                    Text("已按「\(choice.label)」纠正：\(choice.effect)")
                        .font(.system(size: 12.5))
                        .foregroundStyle(LM.Color.ink2)
                } else {
                    Text("如果我讲错了，直接说「不是这样」。被否认的推断会标 "
                         + "\(part.reference) 并从下次上下文移除，我不会再用它说话。")
                        .font(.system(size: 12.5))
                        .lineSpacing(3)
                    Button("这里不对 ›", action: onCorrect)
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(LM.Color.sage)
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 11)
            .frame(maxWidth: .infinity, alignment: .leading)
            .chatBubble(.leading, fill: LM.Color.blueSoft)
        }
    }
}

// MARK: - D16 主动提醒进入会话

struct ChatProactiveStamp: View {
    let model: ChatViewModel
    let message: ChatMessage
    let part: ChatProactiveStampPart

    var body: some View {
        // 一条带来源行的 AI 消息，不是弹窗、不是角标（原型 1618 行）。
        // 撤回入口是唯一能让这条提醒立刻闭嘴的地方，撤了就不再重复出现。
        if model.isProactiveRetracted(message.focusGoalID) {
            Text("好的，这条不再提了。")
                .font(.system(size: 10.5))
                .foregroundStyle(LM.Color.ink3)
                .padding(.leading, 2)
        } else {
            HStack(alignment: .top, spacing: 8) {
                Text(part.stamp)
                    .font(.system(size: 10.5, design: .monospaced))
                    .foregroundStyle(LM.Color.ink3)
                Spacer(minLength: 6)
                Button("不用提醒了") {
                    model.retractProactiveReminder(messageID: message.id, goalID: message.focusGoalID)
                }
                .font(.system(size: 10.5, weight: .medium))
                .foregroundStyle(LM.Color.ink3)
            }
            .padding(.leading, 2)
        }
    }
}

// MARK: - D18 打字指示器

struct ChatTypingIndicator: View {
    @State private var phase = 0
    private let timer = Timer.publish(every: 0.32, on: .main, in: .common).autoconnect()

    var body: some View {
        HStack(spacing: 4) {
            ForEach(0..<3, id: \.self) { i in
                Circle()
                    .fill(LM.Color.ink3)
                    .frame(width: 6, height: 6)
                    .opacity(phase == i ? 1 : 0.28)
                    .offset(y: phase == i ? -2 : 0)
            }
            Text(ChatCopy.streamTail)
                .font(.system(size: 10.5))
                .foregroundStyle(LM.Color.ink3)
                .padding(.leading, 4)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .background(LM.Color.card, in: RoundedRectangle(cornerRadius: 17, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 17, style: .continuous)
            .strokeBorder(LM.Color.line, lineWidth: 1))
        .onReceive(timer) { _ in phase = (phase + 1) % 3 }
        .accessibilityLabel("AI 正在输入")
    }
}

// MARK: - 焦点横幅 D15

struct ChatFocusBanner: View {
    let focus: ChatFocusTarget
    var patchNote: String?
    var onSwitch: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            Text("正在聊：").font(.system(size: 12.5)).foregroundStyle(LM.Color.ink2)
            Text(focus.title).font(.system(size: 12.5, weight: .semibold)).foregroundStyle(LM.Color.ink)
            Text(focus.caption).font(.system(size: 11.5)).foregroundStyle(LM.Color.ink3).lineLimit(1)
            Button("换一个 ›", action: onSwitch)
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(LM.Color.sage)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .background(LM.Color.neutralSoft, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(alignment: .bottomTrailing) {
            if let patchNote {
                Text(patchNote)
                    .font(.system(size: 9.5, design: .monospaced))
                    .foregroundStyle(LM.Color.ink3)
                    .padding(.trailing, 8)
                    .padding(.bottom, 1)
            }
        }
    }
}

// MARK: - 卡片通用排版

/// 原型 236–239 行：AI 气泡尖角在左下，用户气泡尖角在右下，其余角 17pt。
enum ChatBubbleSide {
    case leading
    case trailing
}

struct ChatBubbleModifier: ViewModifier {
    var side: ChatBubbleSide
    var fill: Color
    var border: Color?

    private var shape: UnevenRoundedRectangle {
        UnevenRoundedRectangle(topLeadingRadius: 17,
                              bottomLeadingRadius: side == .leading ? 5 : 17,
                              bottomTrailingRadius: side == .trailing ? 5 : 17,
                              topTrailingRadius: 17,
                              style: .continuous)
    }

    func body(content: Content) -> some View {
        content
            .background(fill, in: shape)
            // UnevenRoundedRectangle 同时是 InsettableShape，描边内收，不溢出气泡尖角。
            .overlay { if let border { shape.strokeBorder(border, lineWidth: 1) } }
    }
}

extension View {
    func chatBubble(_ side: ChatBubbleSide, fill: Color, border: Color? = nil) -> some View {
        modifier(ChatBubbleModifier(side: side, fill: fill, border: border))
    }
}

// MARK: - chips 与图标

/// D9 的 4 个意图 chips：只预填模板，不直接执行操作（原型 1600 行）。
enum ChatIntentChip: String, CaseIterable, Identifiable {
    case record
    case newGoal
    case restart
    case review

    var id: String { rawValue }

    var title: String {
        switch self {
        case .record: return "◐ 记录一件事"
        case .newGoal: return "＋ 新目标"
        case .restart: return "↺ 重新开始一个目标"
        case .review: return "◇ 复盘这周"
        }
    }

    var prefill: String {
        switch self {
        case .record: return "今天做了…"
        case .newGoal: return "我想开始一个目标：…"
        case .restart: return "有个目标断了，我想重新接上"
        case .review: return "陪我复盘这周"
        }
    }
}

enum ChatIcon {
    static var microphone: some View {
        Image(systemName: "mic")
            .font(.system(size: 14))
    }
}

/// E3 里工具的作用分栏：read / write / suggest 三种，客户端不改语义。
enum ChatEffect {
    struct Meta {
        let title: String
        let token: StatusColor
    }

    static func read(_ effect: ToolTraceDTO.Item.Effect) -> Meta {
        switch effect {
        case .read: return Meta(title: "只读", token: .neutral)
        case .write: return Meta(title: "写入 · 已确认", token: .sage)
        case .suggest: return Meta(title: "候选", token: .slateblue)
        }
    }
}
