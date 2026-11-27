import SwiftUI
import LifeMateKit

/// 对话页。对应原型 `LifeMate-iOS高保真交互原型.html` 的 `#chat` 区段
/// （视图树 1514–1540 行，组件 D1–D18，浮层 E1–E6）。
///
/// 三条不可让的边界：
/// · 写入只有 E2 一个入口（`ChatViewModel.confirmCommit()`），卡片主操作只负责打开 E2；
/// · 卡片上「将要写入什么」逐字用服务端 `write_preview`；
/// · 页面不出现红色、角标、待处理计数（红线自查 1714–1719 行）。
struct ChatView: View {
    var focusGoalID: UUID?
    /// 五个页面态（chat-a…chat-e）的原型逐字样例，仅 `#Preview` / 验收对照使用。
    var scene: ChatScene?
    /// 草案卡生命周期样张：410 置灰、>24h 降级。
    var draftFixture: ChatDraftFixture?

    @Environment(AppModel.self) private var app
    @State private var model: ChatViewModel?

    init(focusGoalID: UUID? = nil, scene: ChatScene? = nil, draftFixture: ChatDraftFixture? = nil) {
        self.focusGoalID = focusGoalID
        self.scene = scene
        self.draftFixture = draftFixture
    }

    var body: some View {
        ZStack {
            LM.Color.bg.ignoresSafeArea()
            if let model {
                ChatScreen(model: model)
                    .transition(.opacity)
            } else {
                ChatLoadingView()
            }
        }
        .task {
            if model == nil {
                let vm = ChatViewModel(backend: app.backend)
                vm.focusGoalID = focusGoalID ?? app.currentFocusGoalID
                vm.onFocusChange = { app.currentFocusGoalID = $0 }
                model = vm
            }
            model?.begin(seeded: scene, focus: focusGoalID ?? app.currentFocusGoalID)
            if let draftFixture { model?.apply(draftFixture) }
        }
        // 离开本页：停掉置灰时钟与在途流（消息保留在 `messages`，回来接着看）。
        .onDisappear { model?.leave() }
        // 首页/详情页的「聊聊」入口只改游标，不新开导航栈。
        .onChange(of: app.currentFocusGoalID) { _, new in
            guard let model, model.focusGoalID != new else { return }
            model.focusGoalID = new
        }
    }
}

// MARK: - 页面骨架

private struct ChatScreen: View {
    @Bindable var model: ChatViewModel
    /// 键盘遮挡：chips 行随键盘隐藏，只保留输入行（原型实现要点 1712 行）。
    @FocusState private var composerFocused: Bool

    var body: some View {
        VStack(spacing: 0) {
            // D1 顶部：标题固定 LifeMate，不显示目标名；右上只有历史入口 E4。
            ChatNavBar(model: model)

            ChatStreamArea(model: model, composerFocused: $composerFocused)

            // D9 输入区
            ChatComposerBar(model: model, focused: $composerFocused)
        }
        // 底部四 tab 由 RootView 用 ZStack 叠在页面上，这里自行让位，不用 safeAreaInset 抢占布局。
        .padding(.bottom, ChatMetric.tabBarInset)
        // E2 草案确认 · 全局唯一写入口。
        // 写接口只在这里的「确认」按钮上被调用，任何卡片、任何 chips 都拿不到它。
        .alert("确认写入？",
               isPresented: Binding(get: { model.pendingCommit != nil },
                                    set: { if !$0 { model.dismissCommit() } }),
               presenting: model.pendingCommit) { intent in
            LMButton(title: "再想想", style: .ghost) { model.dismissCommit() }
            LMButton(title: "确认") { Task { await model.confirmCommit() } }
        } message: { intent in
            Text(ChatWriteConfirmCopy.build(intent: intent, offline: model.isOffline))
        }
        // E1 修改草案 / E3 完整工具轨迹 / E4 历史 / E5 记忆纠正 / E6 焦点切换
        .sheet(item: $model.sheet) { sheet in
            ChatSheetRouter(model: model, sheet: sheet)
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
                .presentationBackground(LM.Color.bg)
        }
        .animation(ChatMotion.layout, value: model.messages.count)
        .animation(ChatMotion.layout, value: model.pendingCommit?.id)
    }
}

// MARK: - D1 顶部

private struct ChatNavBar: View {
    let model: ChatViewModel

    var body: some View {
        HStack(alignment: .center, spacing: 10) {
            // D1：单主会话，返回不新建会话，只滚到最上面。
            Button {
                model.scrollRequest = .top
            } label: {
                Text("‹ 会话")
                    .font(LM.Font.sub)
                    .foregroundStyle(LM.Color.ink2)
            }
            Spacer(minLength: 0)
            HStack(spacing: 6) {
                Text("LifeMate").font(LM.Font.navTitle)
                // 连接态取最近一次请求结果，客户端不做主动心跳推断。
                Text(model.isOffline ? "离线" : "在线")
                    .font(.system(size: 10.5, design: .monospaced))
                    .foregroundStyle(LM.Color.ink3)
            }
            Spacer(minLength: 0)
            Button {
                model.sheet = .history
            } label: {
                Image(systemName: "clock.arrow.circlepath")
                    .font(.system(size: 15))
                    .foregroundStyle(LM.Color.ink2)
            }
            .accessibilityLabel("历史对话")
        }
        .padding(.horizontal, LM.Metric.pad)
        .frame(height: 48)
        .background(LM.Color.card)
        .overlay(alignment: .bottom) {
            Rectangle().fill(LM.Color.line).frame(height: 1)
        }
    }
}

// MARK: - D15 + 消息流

private struct ChatStreamArea: View {
    @Bindable var model: ChatViewModel
    var composerFocused: FocusState<Bool>.Binding

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 12) {
                    // D15 焦点横幅：只在已锁定 current_focus 且与最近对话相关时出现。
                    if model.showsFocusBanner, let focus = model.focusTarget {
                        ChatFocusBanner(focus: focus,
                                        patchNote: model.focusPatchNote,
                                        onSwitch: { model.sheet = .focus })
                            .id(ChatAnchor.focus)
                    }

                    // 空会话态：一条开放提问，不做功能轮播、不给 6 个建议 prompt。
                    ForEach(model.messages) { message in
                        ChatMessageRow(model: model, message: message)
                            .id(message.id)
                    }

                    // D18 打字指示器（按 token 合并，不做逐字打字机）
                    if model.isStreaming { ChatTypingIndicator().id(ChatAnchor.typing) }
                }
                .padding(.horizontal, LM.Metric.pad)
                .padding(.top, 14)
                .padding(.bottom, 24)
            }
            .scrollIndicators(.hidden)
            // 卡片 resolve 后高度变小，同一次事务里 easeOut(0.25) 避免跳动。
            .animation(ChatMotion.resolve, value: model.streamSignature)
            .onChange(of: model.streamSignature) { _, _ in
                guard let last = model.messages.last else { return }
                withAnimation(ChatMotion.resolve) {
                    if model.isStreaming {
                        proxy.scrollTo(ChatAnchor.typing, anchor: .bottom)
                    } else {
                        proxy.scrollTo(last.id, anchor: .bottom)
                    }
                }
            }
            .onChange(of: model.scrollRequest) { _, request in
                switch request {
                case .top:
                    withAnimation(ChatMotion.layout) { proxy.scrollTo(ChatAnchor.focus, anchor: .top) }
                case .bottom:
                    if let last = model.messages.last {
                        withAnimation(ChatMotion.layout) { proxy.scrollTo(last.id, anchor: .bottom) }
                    }
                case nil: break
                }
                model.scrollRequest = nil
            }
        }
        .background(LM.Color.bg)
    }
}

enum ChatAnchor {
    static let focus = "chat-anchor-focus"
    static let typing = "chat-anchor-typing"
}

extension ChatViewModel {
    /// 滚动与动画的驱动量：消息数 × 卡片数 × 末段文本长度，delta 追加时自然变化。
    var streamSignature: Int {
        let textCount = messages.last?.parts.reduce(0) { total, part in
            if case .text(let text) = part { return total + text.text.count }
            return total
        } ?? 0
        return messages.count &* 1009 &+ (messages.last?.parts.count ?? 0) &+ textCount
    }
}

// MARK: - D9 输入区

private struct ChatComposerBar: View {
    @Bindable var model: ChatViewModel
    var focused: FocusState<Bool>.Binding

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            // D9 意图 chips：只预填模板，不直接执行操作（原型 1600 行）。
            if !focused.wrappedValue {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 7) {
                        ForEach(ChatIntentChip.allCases) { chip in
                            Button {
                                model.draftText = chip.prefill
                                focused.wrappedValue = true
                            } label: {
                                Text(chip.title)
                                    .font(LM.Font.tag)
                                    .foregroundStyle(LM.Color.ink2)
                                    .padding(.horizontal, 11)
                                    .padding(.vertical, 6)
                                    .background(LM.Color.card, in: Capsule())
                                    .overlay(Capsule().strokeBorder(LM.Color.line2, lineWidth: 1))
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.horizontal, 1)
                }
            }

            HStack(alignment: .bottom, spacing: 9) {
                // 语音按钮渲染为禁用态，保留位置但不隐藏能力边界（原型 1601 行）。
                Button {} label: {
                    ChatIcon.microphone
                        .foregroundStyle(LM.Color.ink3)
                        .frame(width: 34, height: 34)
                        .background(LM.Color.line2, in: Circle())
                }
                .disabled(true)
                .accessibilityLabel("语音输入：后续版本")

                HStack(alignment: .bottom, spacing: 6) {
                    TextField(ChatCopy.placeholder, text: $model.draftText, axis: .vertical)
                        .font(LM.Font.body)
                        .lineLimit(1...4)
                        .focused(focused)
                        .padding(.leading, 2)
                    // D18：流式期间这里变成「打断」，点输入区也可打断。
                    Button {
                        if model.isStreaming {
                            model.interrupt()
                        } else {
                            model.send()
                        }
                    } label: {
                        Image(systemName: model.isStreaming ? "stop.fill" : "arrow.up")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(model.isStreaming || canSend ? LM.Color.card : LM.Color.ink3)
                            .frame(width: 32, height: 32)
                            .background(model.isStreaming || canSend ? LM.Color.sage : LM.Color.line2,
                                        in: Circle())
                    }
                    .buttonStyle(.plain)
                    .disabled(!model.isStreaming && !canSend)
                    .accessibilityLabel(model.isStreaming ? "打断" : "发送")
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(LM.Color.card,
                            in: RoundedRectangle(cornerRadius: LM.Metric.buttonRadius, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: LM.Metric.buttonRadius, style: .continuous)
                    .strokeBorder(model.draftText.isEmpty ? LM.Color.line2 : LM.Color.sage, lineWidth: 1))
            }

            // 原型 1412 行：把「输入为空时发送置灰」这条规则写在界面上。
            Text(model.isStreaming ? "正在输入 · 点输入区可打断"
                 : "输入为空时发送置灰 · 流式期间显示「正在输入」且可打断")
                .font(.system(size: 10.5))
                .foregroundStyle(LM.Color.ink3)
        }
        .padding(.horizontal, LM.Metric.pad)
        .padding(.top, 10)
        .padding(.bottom, 10)
        .background(LM.Color.bg)
        .overlay(alignment: .top) {
            Rectangle().fill(LM.Color.line).frame(height: 1)
        }
    }

    private var canSend: Bool {
        !model.draftText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
}

// MARK: - 加载态

private struct ChatLoadingView: View {
    var body: some View {
        VStack(spacing: 10) {
            ChatTypingIndicator()
            Text("正在打开对话").font(LM.Font.meta).foregroundStyle(LM.Color.ink3)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

// MARK: - 尺寸

enum ChatMetric {
    /// LMTabBar 实测高度（8 + 内容 47 + 6），页面自己让位。
    static let tabBarInset: CGFloat = 62
    /// E1 输入框圆角，原型 `.field input` 用 10px（比卡片更紧）。
    static let inputRadius: CGFloat = LM.Metric.buttonRadius
}

/// 草案卡与浮层专用的字号档，取自原型 `.msgcard` / `.sheet` 的 CSS（236–260 行）。
/// 不塞进 `LM.Font`，避免污染全局 token。
enum ChatFont {
    /// 原型 `.mc-k`：10.5px + 字距，草案卡顶部的「草案 · …」标签。
    static let cardLabel = SwiftUI.Font.system(size: 10.5, weight: .semibold)
    /// 原型 `.mc-row`：字段名。
    static let fieldLabel = SwiftUI.Font.system(size: 12.5, weight: .medium)
    /// 原型 `.mc-row b`：字段值。
    static let fieldValue = SwiftUI.Font.system(size: 12.5)
    /// 技术字段（uuid / 时间戳）用等宽，中性排版。
    static let mono11 = SwiftUI.Font.system(size: 11, weight: .regular, design: .monospaced)
    /// 卡片内的小按钮。
    static let smallButton = SwiftUI.Font.system(size: 12.5, weight: .medium)
    /// 浮层标题。
    static let sheetTitle = SwiftUI.Font.system(size: 15, weight: .semibold)
}

/// 原型实现要点 1707 行：卡片 resolve 后高度变小，同事务用 easeOut(0.25)。
enum ChatMotion {
    static let resolve = Animation.easeOut(duration: 0.25)
    static let layout = Animation.easeOut(duration: 0.2)
}

// MARK: - E2 文案
//
// 逐字搬运服务端 write_preview，客户端只加一句「你改过」的说明（原型 1737 行 warn）。

enum ChatWriteConfirmCopy {
    static func build(intent: ChatCommitIntent, offline: Bool) -> String {
        var lines = intent.preview
        if intent.modified { lines.append("（含你在 E1 里改过的字段）") }
        if offline { lines.append(ChatCopy.offlineHint) }
        return lines.joined(separator: "\n")
    }
}

// MARK: - 预览

#Preview("chat-b 草案卡 + trace 展开") {
    ChatView(scene: .recordAction)
        .environment({
            let app = AppModel(backend: MockBackend())
            app.currentFocusGoalID = ChatTranscript.goals.recommendedSystem
            return app
        }())
}

#Preview("chat-a 创建目标") {
    ChatView(scene: .createGoal)
        .environment(AppModel(backend: MockBackend()))
}

#Preview("chat-c 调整计划") {
    ChatView(scene: .adjustPlan)
        .environment(AppModel(backend: MockBackend()))
}

#Preview("chat-d 恢复中断") {
    ChatView(scene: .resumeRecovery)
        .environment(AppModel(backend: MockBackend()))
}

#Preview("chat-e 上下文追溯") {
    ChatView(scene: .traceContext)
        .environment(AppModel(backend: MockBackend()))
}

#Preview("410 过期草案 · 置灰 + 一键重新确认") {
    ChatView(scene: .recordAction, draftFixture: .expired410)
        .environment(AppModel(backend: MockBackend()))
}
