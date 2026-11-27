import SwiftUI
import LifeMateKit

// 草案确认卡。对应原型 D4 / D5 / D7 / D10 / D13（1567–1594、1605–1620 行）。
//
// 这张卡是整页的安全边界：它展示的「将要写入什么」逐字来自服务端 `write_preview`，
// 它展示的字段逐字来自 `fields[]`；主操作只打开 E2，写接口不在这里被调用。

struct ChatDraftCard: View {
    let model: ChatViewModel
    let part: ChatDraftPart

    private var state: ChatDraftState { model.effectiveState(of: part) }
    private var spec: ChatDraftSpec { ChatDraftSpec(kind: part.draft.kind) }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ChatCardHeader(kicker)
            ForEach(part.draft.fields, id: \.key) { field in
                ChatCardRow(label: ChatFieldLabel.label(for: field.key),
                            value: ChatFieldLabel.display(of: field, in: part),
                            tag: ChatFieldLabel.originTag(of: field, in: part),
                            technical: ChatFieldLabel.isTechnical(field.key))
            }
            ChatCardNote(part.draft.writePreview.joined(separator: "\n"))
                .padding(.top, 7)
            buttons
        }
        .padding(15)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(LM.Color.card, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous)
            .strokeBorder(borderColor, lineWidth: 1))
        .opacity(dimmed ? 0.7 : 1)
        .animation(ChatMotion.resolve, value: stateKey)
    }

    // MARK: 卡片头

    private var kicker: String {
        switch state {
        case .resolved(at: let at, _):
            // D5 resolve 态：key 改成「已由你确认 · HH:mm」，内容不变、位置不跳。
            return "已由你确认 · \(ChatCopy.time(at))"
        case .rejected:
            return "这次不算 · rejected 记录保留"
        case .skipped:
            return ChatCopy.skipped
        default:
            return spec.kicker
        }
    }

    private var borderColor: Color {
        state == .rejected || state == .skipped ? LM.Color.line : LM.Color.line2
    }

    private var dimmed: Bool {
        switch state {
        case .stale, .needsReconfirm, .skipped, .rejected, .resolved: return true
        default: return false
        }
    }

    private var stateKey: String {
        switch state {
        case .open: return "open"
        case .committing: return "committing"
        case .resolved: return "resolved"
        case .rejected: return "rejected"
        case .stale: return "stale"
        case .needsReconfirm: return "needs-reconfirm"
        case .conflict: return "conflict"
        case .skipped: return "skipped"
        }
    }

    // MARK: 按钮区 D5

    @ViewBuilder private var buttons: some View {
        switch state {
        case .open:
            HStack(spacing: 7) {
                // 「改一下」只开 E1，不动数据。
                LMButton(title: "改一下", style: .secondary) {
                    model.sheet = .editor(part.draft.draftID)
                }
                LMButton(title: spec.primaryTitle, style: .primary) {
                    // E2 草案确认的唯一触发点：这里只请求弹层，不调写接口。
                    model.requestCommit(draftID: part.draft.draftID)
                }
            }
            if spec.dismissible {
                Button("先不做") { Task { await model.reject(draftID: part.draft.draftID) } }
                    .font(LM.Font.tag)
                    .foregroundStyle(LM.Color.ink3)
                    .padding(.top, 8)
            }
            if model.isOffline {
                ChatCardNote(ChatCopy.offlineHint).padding(.top, 6)
            }
        case .committing:
            HStack(spacing: 7) {
                ChatPrimaryActionButton(title: "确认中…", enabled: false) {}
                Spacer()
            }
        case .conflict(let message):
            // 409：按意图×写入矩阵回落成中性提示 + 重新确认，绝不静默失败。
            VStack(alignment: .leading, spacing: 8) {
                ChatCardNote(message).padding(.top, 9)
                ChatPrimaryActionButton(title: "重新确认") {
                    model.requestCommit(draftID: part.draft.draftID)
                }
            }
        case .stale, .needsReconfirm:
            // 草案 > 30 分钟未确认（或服务端 410）：置灰但给一键重新确认，无红点无计数。
            VStack(alignment: .leading, spacing: 8) {
                ChatCardNote(staleNote).padding(.top, 9)
                ChatPrimaryActionButton(title: "一键重新确认") {
                    model.renew(draftID: part.draft.draftID)
                }
            }
        case .resolved(_, let written):
            // 确认之后卡片原地变已确认，字段保留便于回看（原型 1568 行）。
            if !written.isEmpty {
                ChatCardNote("服务端返回：\(written.joined(separator: " / "))").padding(.top, 8)
            }
        case .rejected:
            ChatCardNote("这条已经记成「这次不算」，保留在这里，不会再提醒你，也不进时间线。")
                .padding(.top, 8)
        case .skipped:
            // > 24h 降级：一句话收尾，不提供任何催促入口。
            ChatCardNote("这次没确认，已跳过。需要的话再说一句，我会重新出一张卡。")
                .padding(.top, 8)
        }
    }

    private var staleNote: String {
        switch state {
        case .needsReconfirm(let reason): return reason + " 想确认的话点下面，我再看一次当前状态。"
        default: return "这张卡放了 30 分钟以上，先让它安静下来。还在意的话一键重新确认。"
        }
    }
}

// MARK: - 卡片排版件
//
// 原型 `.msgcard .mc-k::before` 是一根琥珀色短横（247 行），代表「这是草案」而不是结论。

struct ChatCardHeader: View {
    let text: String
    init(_ text: String) { self.text = text }

    var body: some View {
        HStack(spacing: 6) {
            Rectangle().fill(LM.Color.amber).frame(width: 12, height: 1.5)
            Text(text)
                .font(ChatFont.cardLabel)
                .tracking(1.2)
                .foregroundStyle(LM.Color.ink3)
        }
        .padding(.bottom, 8)
    }
}

struct ChatCardRow: View {
    let label: String
    let value: String
    var tag: String?
    var technical = false

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            HStack(spacing: 4) {
                Text(label)
                    .font(ChatFont.fieldLabel)
                    .foregroundStyle(LM.Color.ink3)
                if let tag {
                    Text(tag)
                        .font(.system(size: 9.5))
                        .foregroundStyle(LM.Color.ink3)
                        .padding(.horizontal, 4)
                        .padding(.vertical, 1)
                        .background(LM.Color.neutralSoft, in: RoundedRectangle(cornerRadius: 4, style: .continuous))
                }
            }
            Spacer(minLength: 10)
            Text(value)
                .font(technical ? ChatFont.mono11 : ChatFont.fieldValue)
                .foregroundStyle(value.isEmpty ? LM.Color.ink3 : LM.Color.ink)
                .multilineTextAlignment(.trailing)
                .frame(maxWidth: 190, alignment: .trailing)
        }
        .padding(.vertical, 4)
        .overlay(alignment: .bottom) {
            Rectangle().fill(LM.Color.line).frame(height: 1)
        }
    }
}

/// 卡片底部的来源说明。原型 D7 的红线文案就写在这里，逐字来自 write_preview。
struct ChatCardNote: View {
    let text: String
    init(_ text: String) { self.text = text }

    var body: some View {
        Text(text)
            .font(.system(size: 11))
            .lineSpacing(2)
            .foregroundStyle(LM.Color.ink3)
            .padding(.horizontal, 9)
            .padding(.vertical, 6)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(LM.Color.line.opacity(0.5), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
    }
}

struct ChatPrimaryActionButton: View {
    let title: String
    var enabled = true
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(ChatFont.smallButton)
                .foregroundStyle(LM.Color.card)
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
                .frame(maxWidth: .infinity)
                .background(enabled ? LM.Color.sage : LM.Color.ink3,
                            in: RoundedRectangle(cornerRadius: LM.Metric.buttonRadius, style: .continuous))
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
    }
}

// MARK: - 四种草案的头部与按钮口径

/// 按 `DraftKind` 分派（矩阵 1649 行）。客户端不按文本意图猜类型，只用接口给的 kind。
struct ChatDraftSpec {
    let kind: DraftKind

    var kicker: String {
        switch kind {
        case .goalDraft: return "草案 · 创建意图"
        case .actionDraft: return "草案 · 记一笔"
        case .recoveryDraft: return "草案 · 恢复中断"
        case .planDraft: return "草案 · 调整计划"
        case .reflectionDraft: return "草案 · 复盘"
        case .memoryDraft: return "草案 · 记忆修订"
        case .unknown: return "草案 · 待确认"
        }
    }

    var primaryTitle: String {
        switch kind {
        case .goalDraft: return "就这样开始"
        case .actionDraft: return "确认记一笔"
        case .recoveryDraft: return "就按这个恢复"
        case .planDraft: return "确认这次调整"
        case .reflectionDraft: return "确认这份复盘"
        case .memoryDraft: return "确认这条修订"
        case .unknown: return "确认写入"
        }
    }

    /// 只有创建与恢复给「先不做」；记一笔与调整计划的退出方式是修改或不再回应。
    var dismissible: Bool {
        kind == .goalDraft || kind == .recoveryDraft
    }
}

// MARK: - 字段名与取值口径
//
// 原型 1587 行：卡片上出现 goal_id、occurred_at 这类技术串是草案预览的正常部分，
// 但必须配中文说明。标签只是显示口径，要写入的内容仍然只用接口给的 value。

enum ChatFieldLabel {
    private static let chinese: [String: String] = [
        "name": "名称",
        "domain": "领域",
        "motivation": "动机",
        "success_snapshot": "成功的样子",
        "start_mode": "起始方式",
        "content": "做了什么",
        "goal_id": "关联目标",
        "occurred_at": "日期",
        "due_at": "定在哪天",
        "task_ids": "任务",
        "change_note": "调整项",
        "note": "备注",
        "outcome": "结果",
    ]

    /// 没有中文映射的键原样显示，避免客户端编造字段含义。
    static func label(for key: String) -> String {
        chinese[key] ?? key
    }

    static func isTechnical(_ key: String) -> Bool {
        key.contains("_") || key == "task_ids"
    }

    static func display(of field: DraftFieldDTO, in part: ChatDraftPart) -> String {
        guard let value = part.displayValue(of: field) else { return "你没说" }
        switch value {
        case .string(let text):
            return text.isEmpty ? "你没说" : text
        case .int(let number):
            return String(number)
        case .double(let number):
            return number == number.rounded() ? String(Int(number)) : String(number)
        case .bool(let flag):
            return flag ? "是" : "否"
        case .date(let date):
            return dayString(date)
        case .uuid(let id):
            if let hit = field.candidates?.first(where: { $0.goalID == id })?.title { return hit }
            return "已选目标 · " + String(id.uuidString.prefix(4))
        }
    }

    /// 字段来源标签（1553 行）：原话 / 推断 / 你没说，中性排版不做评分。
    static func originTag(of field: DraftFieldDTO, in part: ChatDraftPart) -> String? {
        if part.edits[field.key] != nil { return "你改过" }
        guard let origin = field.origin else { return nil }
        switch origin {
        case .quote: return "原话"
        case .inferred: return "推断"
        case .absent: return "你没说"
        case .unknown: return nil
        }
    }

    private static func dayString(_ date: Date) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "zh_CN")
        f.dateFormat = "yyyy-MM-dd"
        return f.string(from: date)
    }
}

// MARK: - 预览

#Preview("D7 草案卡 · 待确认") {
    ChatStandaloneCard(draft: ChatTranscript.actionDraft, state: .open)
}

#Preview("D4 草案卡 + D11 trace 展开") {
    ChatStandaloneCard(draft: ChatTranscript.goalDraft, state: .open, showsTrace: true)
}

#Preview("D5 草案卡 · 410 过期置灰") {
    ChatStandaloneCard(draft: ChatTranscript.actionDraft,
                       state: .needsReconfirm("这次没确认，草案已过期。"))
}

/// 独立渲染一张草案卡，供验收对照原型 chat-a…chat-d 的卡片形态。
struct ChatStandaloneCard: View {
    let draft: DraftCardDTO
    let state: ChatDraftState
    var showsTrace = false

    @State private var model: ChatViewModel?

    var body: some View {
        ZStack {
            LM.Color.bg.ignoresSafeArea()
            if let model {
                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        ChatDraftCard(model: model, part: part)
                        if showsTrace {
                            ChatProvenanceLine(part: ChatTranscript.expandedTrace,
                                               onOpen: { model.sheet = .trace(ChatTranscript.expandedTrace.id) })
                        }
                    }
                    .padding(LM.Metric.pad)
                }
            }
        }
        .task {
            guard model == nil else { return }
            let vm = ChatViewModel(backend: MockBackend())
            vm.adopt(part: part)
            if showsTrace { vm.adopt(trace: ChatTranscript.expandedTrace.trace) }
            model = vm
        }
    }

    private var part: ChatDraftPart {
        ChatDraftPart(id: UUID(), draft: draft, shownAt: Date().addingTimeInterval(-5 * 60), state: state)
    }
}
