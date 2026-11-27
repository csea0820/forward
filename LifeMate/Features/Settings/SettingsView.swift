import SwiftUI
import LifeMateKit

/// App 内设置页。本期只有两块真实能力：模型服务与本地数据。
///
/// 存在的理由：这是一个能装机自用的 App，数据全在设备上，
/// 所以「Key 放哪」「示例数据怎么进出」「怎么清空重来」必须用户在界面里就能操作，
/// 不能靠改 plist 重装。系统权限、通知等仍走系统设置，这里不重复做。
///
/// Key 只写 Keychain（见 `ModelSettings`），页面上一律不回显明文。
struct SettingsView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss

    @State private var baseURL = ""
    @State private var modelName = ""
    @State private var apiKey = ""
    @State private var keyHint = ""
    @State private var notice: GoalNotice?
    @State private var confirmClear = false

    var body: some View {
        ScrollView(showsIndicators: false) {
            VStack(alignment: .leading, spacing: 18) {
                HStack(spacing: 8) {
                    // 导航栏在本 App 是全局隐藏的（RootView），返回按钮自己画，
                    // 与详情页 C 层同一套做法。
                    Button { dismiss() } label: {
                        Image(systemName: "chevron.left")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(LM.Color.ink)
                            .frame(width: 30, height: 30)
                            .background(LM.Color.card, in: Circle())
                            .overlay(Circle().strokeBorder(LM.Color.line, lineWidth: 1))
                    }
                    .accessibilityLabel("返回")
                    Text("设置").font(LM.Font.navTitle).foregroundStyle(LM.Color.ink)
                    Spacer()
                }

                modelSection
                dataSection
                footer
            }
            .padding(.horizontal, LM.Metric.pad)
            .padding(.top, 14)
            .padding(.bottom, 30)
        }
        .background(LM.Color.bg)
        .confirmationDialog("清空本地数据？",
                            isPresented: $confirmClear,
                            titleVisibility: .visible) {
            Button("全部清空", role: .destructive) { clearData() }
            Button("取消", role: .cancel) {}
        } message: {
            Text("目标、阶段、任务和行动记录都会从这台设备上删掉，找不回来。")
        }
        .overlay(alignment: .bottom) {
            if let notice {
                GoalToast(notice: notice) { self.notice = nil }
            }
        }
        .onAppear(perform: loadValues)
    }

    // MARK: - 模型服务

    private var modelSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            SectionTitle("AI 对话")
            Text(statusLine)
                .font(LM.Font.meta)
                .foregroundStyle(ModelSettings.isConfigured ? LM.Color.sage : LM.Color.ink3)
                .fixedSize(horizontal: false, vertical: true)

            SettingsField(label: "接口地址",
                          placeholder: "https://api.openai.com/v1",
                          text: $baseURL,
                          keyboard: .URL)
            SettingsField(label: "模型名",
                          placeholder: "gpt-4o-mini",
                          text: $modelName)
            SettingsField(label: "API Key" + (keyHint.isEmpty ? "" : "（\(keyHint)）"),
                          placeholder: keyHint.isEmpty ? "sk-…" : "留空表示不改",
                          text: $apiKey,
                          secure: true)

            HStack(spacing: 10) {
                LMButton(title: "保存", style: .primary) { save() }
                if !keyHint.isEmpty {
                    LMButton(title: "清除 Key", style: .secondary) { clearKey() }
                }
            }
            .padding(.top, 2)

            Text("没配 Key 也能用：对话退回本地的固定回复，目标、任务、记录这些照常。配了之后对话才会真的读你的数据并给出可确认的草案。地址默认接阿里云百炼，换别家只要改上面两行。")
                .font(LM.Font.tag)
                .foregroundStyle(LM.Color.ink3)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var statusLine: String {
        if let config = ModelSettings.resolved() {
            let host = config.baseURL.host ?? config.baseURL.absoluteString
            return "已接通：\(config.model) @ \(host)"
        }
        return "缺 API Key。地址和模型名已经默认好（阿里云百炼 / qwen-plus），只把 Key 填进来就能用。"
    }

    // MARK: - 本地数据

    private var dataSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            SectionTitle("这台设备上的数据")
            Text("现在存着 \(goalCount) 个目标、\(recordCount) 条记录。全部保存在本机，不上传。")
                .font(LM.Font.meta)
                .foregroundStyle(LM.Color.ink2)
                .fixedSize(horizontal: false, vertical: true)

            HStack(spacing: 10) {
                LMButton(title: "载入示例数据", style: .secondary) { loadSample() }
                LMButton(title: "清空本地数据", style: .secondary) { confirmClear = true }
                    .disabled(goalCount == 0)
            }

            Text("示例数据用来快速看到各种状态长什么样，和你自己的目标并存，可以单独删。")
                .font(LM.Font.tag)
                .foregroundStyle(LM.Color.ink3)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var footer: some View {
        VStack(alignment: .leading, spacing: 6) {
            SectionTitle("说明")
            Text("Key 存在系统钥匙串里，不会写进代码，也不会出现在导出文件里。")
            Text("接口地址必须是 https，明文 http 会被系统直接拦掉。")
        }
        .font(LM.Font.tag)
        .foregroundStyle(LM.Color.ink3)
        .fixedSize(horizontal: false, vertical: true)
    }

    // MARK: - 动作

    private func loadValues() {
        let stored = ModelSettings.stored
        let build = ModelSettings.bundled
        baseURL = [stored.baseURL, build.baseURL, ModelSettings.defaultBaseURL].first { !$0.trimmed.isEmpty } ?? ""
        modelName = [stored.model, build.model, ModelSettings.defaultModel].first { !$0.trimmed.isEmpty } ?? ""
        keyHint = stored.keyHint.isEmpty
            ? (ModelSettings.bundled.apiKey.isEmpty ? "" : "安装包自带")
            : stored.keyHint
        apiKey = ""
    }

    private func save() {
        // Key 留空 = 保留已存的那把，不然每次改地址都得重贴。
        let existing = apiKey.isEmpty ? ModelSettings.apiKey : apiKey
        ModelSettings.save(baseURL: baseURL, model: modelName, apiKey: existing)
        app.refreshChatClient()
        loadValues()
        notice = GoalNotice(text: ModelSettings.isConfigured
            ? "已保存，对话现在走真模型。"
            : "已保存，但配置还不完整。")
    }

    private func clearKey() {
        ModelSettings.clearAPIKey()
        apiKey = ""
        app.refreshChatClient()
        loadValues()
        // 安装包自带 Key 时，删掉钥匙串里那把并不会断开，这点必须说清楚。
        notice = GoalNotice(text: ModelSettings.isConfigured
            ? "已删掉你自己填的 Key，现在用的是安装包自带的那把。"
            : "Key 已删掉，对话退回本地固定回复。", tone: .warning)
    }

    private var local: LocalBackend? { app.backend as? LocalBackend }

    private func loadSample() {
        local?.loadSampleData()
        app.markDataChanged()
        notice = GoalNotice(text: "示例目标已放进来，不覆盖你已有的。")
    }

    private func clearData() {
        local?.clearAllData()
        app.markDataChanged()
        notice = GoalNotice(text: "这台设备上的数据已清空。")
    }

    /// 直接读一次本地库拿计数；设置页不常驻，不值得为它维护一份 ViewModel。
    private var snapshot: Store? {
        local?.currentStoreSnapshot()
    }

    private var goalCount: Int { snapshot?.goals.count ?? 0 }
    private var recordCount: Int { snapshot?.events.count ?? 0 }
}

// MARK: - 小组件

private struct SectionTitle: View {
    let text: String
    init(_ text: String) { self.text = text }

    var body: some View {
        Text(text)
            .font(LM.Font.cardTitle)
            .foregroundStyle(LM.Color.ink)
    }
}

private struct SettingsField: View {
    let label: String
    let placeholder: String
    @Binding var text: String
    var secure = false
    var keyboard: UIKeyboardType = .default

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(label).font(LM.Font.meta).foregroundStyle(LM.Color.ink2)
            Group {
                if secure {
                    SecureField(placeholder, text: $text)
                } else {
                    TextField(placeholder, text: $text)
                        .keyboardType(keyboard)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                }
            }
            .font(LM.Font.body)
            .padding(11)
            .background(LM.Color.card, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 11, style: .continuous)
                .strokeBorder(LM.Color.line2, lineWidth: 1))
        }
    }
}
