import SwiftUI
import LifeMateKit

// 浮层 E1 / E3 / E4 / E5 / E6（原型 1506–1512 行的「浮层索引」表）。
// E2 不在这里：它是居中 alert，唯一写入口，实现于 ChatScreen 内。

struct ChatSheetRouter: View {
    let model: ChatViewModel
    let sheet: ChatSheet

    var body: some View {
        switch sheet {
        case .editor(let draftID):
            ChatDraftEditor(model: model, draftID: draftID)
        case .trace(let traceID):
            ChatToolTraceSheet(model: model, traceID: traceID)
        case .history:
            ChatHistorySheet(model: model)
        case .memoryFix(let messageID):
            ChatMemoryFixSheet(model: model, messageID: messageID)
        case .focus:
            ChatFocusSheet(model: model)
        }
    }
}

// MARK: - 浮层通用外壳

struct ChatSheetScaffold<Content: View>: View {
    let title: String
    var onClose: (() -> Void)?
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text(title).font(ChatFont.sheetTitle)
                Spacer()
                Button("关闭") { onClose?() }
                    .font(LM.Font.sub)
                    .foregroundStyle(LM.Color.ink2)
            }
            .padding(.bottom, 10)
            ScrollView {
                VStack(alignment: .leading, spacing: 12) { content }
            }
        }
        .padding(LM.Metric.pad)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(LM.Color.bg)
    }
}

// MARK: - E1 修改草案
//
// 原型 1509 行：改字段值 / 换归属，按钮「保存并返回草案」；
// 保存后回到卡片，仍需再点确认 —— E1 本身不产生任何写。

struct ChatDraftEditor: View {
    let model: ChatViewModel
    let draftID: UUID

    @State private var edits: [String: String] = [:]
    @State private var picked: [String: UUID] = [:]

    var body: some View {
        ChatSheetScaffold(title: "改一下这张草案", onClose: { model.sheet = nil }) {
            if let part = model.draftPart(draftID) {
                Text("改完回到卡片再看一次，确认才写。这一层不会改动你的任何记录。")
                    .font(LM.Font.meta)
                    .foregroundStyle(LM.Color.ink3)

                ForEach(part.draft.fields, id: \.key) { field in
                    editorRow(for: field, part: part)
                }

                LMButton(title: "保存并返回草案", style: .primary, fullWidth: true) {
                    save(part: part)
                    model.sheet = nil
                }
                .padding(.top, 6)
            }
        }
    }

    @ViewBuilder
    private func editorRow(for field: DraftFieldDTO, part: ChatDraftPart) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            Text(ChatFieldLabel.label(for: field.key)).font(ChatFont.fieldLabel)
            if let candidates = field.candidates, !candidates.isEmpty {
                // 归属只能从服务端给的候选里选，外加「还不确定」这个合法出口。
                ForEach(candidates, id: \.goalID) { candidate in
                    Button {
                        picked[field.key] = candidate.goalID
                    } label: {
                        HStack {
                            Image(systemName: picked[field.key] == candidate.goalID
                                  ? "largecircle.fill.circle" : "circle")
                                .font(.system(size: 13))
                                .foregroundStyle(LM.Color.sage)
                            Text(candidate.title).font(LM.Font.body)
                            Spacer()
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
                Toggle(isOn: unassignedBinding(for: field.key)) {
                    Text("还不确定").font(LM.Font.sub).foregroundStyle(LM.Color.ink2)
                }
                .tint(LM.Color.sage)
            } else {
                TextField("留空表示这条先不定", text: editBinding(for: field, part: part))
                    .font(LM.Font.body)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 10)
                    .background(LM.Color.card,
                                in: RoundedRectangle(cornerRadius: ChatMetric.inputRadius, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: ChatMetric.inputRadius, style: .continuous)
                        .strokeBorder(LM.Color.line2, lineWidth: 1))
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(LM.Color.card, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous)
            .strokeBorder(LM.Color.line, lineWidth: 1))
    }

    private func editBinding(for field: DraftFieldDTO, part: ChatDraftPart) -> Binding<String> {
        Binding(get: {
            edits[field.key] ?? ChatFieldLabel.display(of: field, in: part)
        }, set: { edits[field.key] = $0 })
    }

    private func unassignedBinding(for key: String) -> Binding<Bool> {
        Binding(get: { picked[key] == nil && edits[key] == "" },
                set: { if $0 { picked[key] = nil; edits[key] = "" } })
    }

    private func save(part: ChatDraftPart) {
        for field in part.draft.fields {
            if let goalID = picked[field.key] {
                model.updateField(draftID: draftID, key: field.key, to: .uuid(goalID))
            } else if let text = edits[field.key], !text.isEmpty {
                model.updateField(draftID: draftID, key: field.key, to: ChatFieldCodec.encode(text, like: field.value))
            } else if edits[field.key] == "" {
                // 「还不确定」= 该字段存 NULL，发送时整键省略。
                model.updateField(draftID: draftID, key: field.key, to: nil)
            }
        }
    }
}

/// 编辑框里的字符串按原字段类型回转，避免把 duration 写成文本（客户端只做类型转换，不加判断）。
enum ChatFieldCodec {
    static func encode(_ text: String, like value: DraftValue?) -> DraftValue {
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        switch value {
        case .int:
            return .int(Int(trimmed) ?? 0)
        case .double:
            return .double(Double(trimmed) ?? 0)
        case .date(let original):
            return .date(ChatDateParser.day(trimmed) ?? original)
        case .bool:
            return .bool(trimmed == "是" || trimmed.lowercased() == "true")
        default:
            return .string(trimmed)
        }
    }
}

/// E1 里手输日期的最小解析，解析不出来就保留原值，不猜。
enum ChatDateParser {
    static func day(_ text: String) -> Date? {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd"
        return f.date(from: text)
    }
}

// MARK: - E3 完整工具轨迹
//
// 原型 1467 行：客户端只读这份响应；trace 里的写入痕迹由服务端记录，
// 模型自己说写了什么都不算数。

struct ChatToolTraceSheet: View {
    let model: ChatViewModel
    let traceID: UUID

    var body: some View {
        ChatSheetScaffold(title: "这次调用了哪些工具", onClose: { model.sheet = nil }) {
            if let part = model.tracePart(traceID) {
                HStack(spacing: 10) {
                    ChatTraceCounter(value: part.trace.reads, label: "读")
                    ChatTraceCounter(value: part.trace.writes, label: "写")
                }
                ForEach(part.trace.items, id: \.id) { item in
                    ChatTraceRow(item: item)
                }
                Text("这些只是服务端返回的调用清单。真发生过的写入以卡片确认后的回执为准，"
                     + "模型自己说「我写了什么」不算数。")
                    .font(LM.Font.meta)
                    .foregroundStyle(LM.Color.ink3)
            }
        }
    }
}

struct ChatTraceCounter: View {
    let value: Int
    let label: String

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(String(value))
                .font(.system(size: 17, weight: .medium, design: .monospaced))
                .foregroundStyle(LM.Color.ink)
            Text(label).font(LM.Font.meta).foregroundStyle(LM.Color.ink3)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(10)
        .background(LM.Color.card, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous)
            .strokeBorder(LM.Color.line, lineWidth: 1))
    }
}

/// E3 的单行轨迹：中性排版，只有工具名 + 作用 + 证据，不出现置信度百分比。
struct ChatTraceRow: View {
    let item: ToolTraceDTO.Item

    var body: some View {
        let meta = ChatEffect.read(item.effect)
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .top, spacing: 8) {
                // 工具名保留技术串，作用用中文说明（原型 1553 行）。
                Text(item.tool)
                    .font(ChatFont.mono11)
                    .foregroundStyle(LM.Color.ink2)
                Spacer(minLength: 6)
                StatusChip(meta.title, meta.token)
            }
            ForEach(item.evidence, id: \.self) { line in
                Text(line)
                    .font(.system(size: 11.5))
                    .foregroundStyle(LM.Color.ink3)
            }
        }
        .padding(.vertical, 8)
        .padding(.horizontal, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(LM.Color.card, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous)
            .strokeBorder(LM.Color.line, lineWidth: 1))
    }
}

// MARK: - E4 历史对话
//
// 原型 1449 行：MVP 是单主会话 + current_focus 游标，这里按目标归档，只读。

struct ChatHistorySheet: View {
    let model: ChatViewModel

    var body: some View {
        ChatSheetScaffold(title: "会话历史", onClose: { model.sheet = nil }) {
            Text("这里按「在聊哪件事」归档，不是一个个独立会话；点开等于把游标挪回去。")
                .font(LM.Font.meta)
                .foregroundStyle(LM.Color.ink3)
            ForEach(model.historyGroups) { group in
                Button {
                    model.switchFocus(to: group.id)
                } label: {
                    VStack(alignment: .leading, spacing: 5) {
                        HStack {
                            Text(group.title).font(LM.Font.sub)
                            Spacer()
                            Text(group.caption)
                                .font(.system(size: 10.5, design: .monospaced))
                                .foregroundStyle(LM.Color.ink3)
                        }
                        Text("\(group.rounds) 轮 · \(group.outcome)")
                            .font(LM.Font.meta)
                            .foregroundStyle(LM.Color.ink3)
                    }
                    .padding(12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(LM.Color.card, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .strokeBorder(model.focusGoalID == group.id ? LM.Color.sage : LM.Color.line,
                                      lineWidth: 1))
                }
                .buttonStyle(.plain)
            }
        }
    }
}

// MARK: - E5 记忆纠正
//
// 原型 1507 行：这是唯一不需要 E2 的写入（invalidated / memory_feedback / valid_until）。

struct ChatMemoryFixSheet: View {
    let model: ChatViewModel
    let messageID: UUID

    @State private var choice: ChatCorrectionChoice = .conclusionWrong

    var body: some View {
        ChatSheetScaffold(title: "哪里不对", onClose: { model.sheet = nil }) {
            Text("只给一个「删除记忆」太粗：我讲错时，错的往往是推断，不是你亲口说过的记录。")
                .font(LM.Font.meta)
                .foregroundStyle(LM.Color.ink3)
            ForEach(ChatCorrectionChoice.allCases) { option in
                Button {
                    choice = option
                } label: {
                    HStack(alignment: .top, spacing: 9) {
                        Image(systemName: choice == option ? "largecircle.fill.circle" : "circle")
                            .font(.system(size: 14))
                            .foregroundStyle(LM.Color.sage)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(option.label).font(LM.Font.sub)
                            Text(option.effect)
                                .font(.system(size: 11))
                                .foregroundStyle(LM.Color.ink3)
                        }
                        Spacer(minLength: 0)
                    }
                    .padding(12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(LM.Color.card, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .strokeBorder(choice == option ? LM.Color.sage : LM.Color.line, lineWidth: 1))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            LMButton(title: "提交", style: .primary, fullWidth: true) {
                model.correctMemory(messageID: messageID, choice: choice)
            }
            .padding(.top, 4)
        }
    }
}

// MARK: - E6 切换焦点
//
// 原型 1503 行：换的是 current_focus 游标，保留本会话已有消息，不清空历史。

struct ChatFocusSheet: View {
    let model: ChatViewModel

    var body: some View {
        ChatSheetScaffold(title: "这次想聊哪件事", onClose: { model.sheet = nil }) {
            Text("换的是「当前在聊哪件事」这个游标，本会话里已经说过的内容都还在。")
                .font(LM.Font.meta)
                .foregroundStyle(LM.Color.ink3)
            ForEach(model.focusTargets) { target in
                Button {
                    model.switchFocus(to: target.id)
                } label: {
                    HStack {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(target.title).font(LM.Font.sub)
                            Text(target.caption).font(LM.Font.meta).foregroundStyle(LM.Color.ink3)
                        }
                        Spacer()
                        if model.focusGoalID == target.id {
                            Image(systemName: "checkmark")
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(LM.Color.sage)
                        }
                    }
                    .padding(12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(LM.Color.card, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .strokeBorder(model.focusGoalID == target.id ? LM.Color.sage : LM.Color.line,
                                      lineWidth: 1))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            Button {
                model.switchFocus(to: nil)
            } label: {
                Text("◇ 不聊具体的事")
                    .font(LM.Font.sub)
                    .foregroundStyle(LM.Color.ink2)
                    .padding(12)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .buttonStyle(.plain)
        }
    }
}
