import Foundation

/// 模型服务配置的来源与存放。
///
/// 三级优先，高优先覆盖低优先：
/// 1. App 内设置页写入的值（baseURL / 模型名存 UserDefaults，Key 存 Keychain）；
/// 2. 随包打进去的 `ModelKey.json`（被 .gitignore 挡住，只在本机存在），自己装机时免配置；
/// 3. 都没配 → 用下面的产品默认（阿里云百炼 OpenAI 兼容端点 + qwen-plus）；
/// 4. 只有 Key 拿不到时才算未配置，对话退回本地占位实现，App 其余功能照常可用。
///
/// Key 绝不写进 .swift 源文件：源文件会被读进编辑器、被索引、被贴进对话。
/// 走 Info.plist 注入也不行——实测 `INFOPLIST_KEY_*` 里自定义的键不会进生成的
/// Info.plist，Xcode 只认它自己那一批。地址和模型名不是秘密，直接写死。
enum ModelSettings {

    static let defaultsKey = "lm.model.settings.v1"

    /// 产品默认服务：阿里云百炼（DashScope）的 OpenAI 兼容模式。
    static let defaultBaseURL = "https://dashscope.aliyuncs.com/compatible-mode/v1"
    static let defaultModel = "qwen-plus"

    struct Values: Codable, Hashable, Sendable {
        var baseURL: String = ""
        var model: String = ""
        /// 只存「有没有」与末 4 位，供设置页回显。真值在 Keychain。
        var keyHint: String = ""
    }

    private static let bundledResource = "ModelKey"

    // MARK: - 读

    static var stored: Values {
        get {
            guard let data = UserDefaults.standard.data(forKey: defaultsKey),
                  let values = try? LMJSON.decoder.decode(Values.self, from: data) else { return Values() }
            return values
        }
        set {
            guard let data = try? LMJSON.encoder.encode(newValue) else { return }
            UserDefaults.standard.set(data, forKey: defaultsKey)
        }
    }

    /// 随包打进来的本机配置（自己装机用）。别人 clone 下来没这个文件，三项都是空串。
    static var bundled: (baseURL: String, model: String, apiKey: String) {
        guard let url = Bundle.main.url(forResource: bundledResource, withExtension: "json"),
              let data = try? Data(contentsOf: url),
              let file = try? LMJSON.decoder.decode(BundledConfig.self, from: data) else {
            return ("", "", "")
        }
        return (file.baseURL ?? "", file.model ?? "", file.apiKey ?? "")
    }

    private struct BundledConfig: Decodable {
        let apiKey: String?
        let baseURL: String?
        let model: String?

        enum CodingKeys: String, CodingKey {
            case apiKey = "api_key"
            case baseURL = "base_url"
            case model
        }
    }

    static var apiKey: String {
        get { KeychainValue.get(service: keychainService, account: keychainAccount) ?? bundled.apiKey }
        set {
            if newValue.isEmpty {
                KeychainValue.delete(service: keychainService, account: keychainAccount)
            } else {
                KeychainValue.set(newValue, service: keychainService, account: keychainAccount)
            }
        }
    }

    /// 组装出实际生效的配置；缺任何一项返回 nil。
    static func resolved() -> OpenAIChatClient.Config? {
        let saved = stored
        let build = bundled
        let rawBase = [saved.baseURL, build.baseURL].first { !$0.trimmed.isEmpty } ?? defaultBaseURL
        let rawModel = [saved.model, build.model].first { !$0.trimmed.isEmpty } ?? defaultModel
        let key = apiKey
        guard let url = URL(string: rawBase.trimmed), url.scheme?.lowercased() == "https" else { return nil }
        guard !rawModel.trimmed.isEmpty, !key.trimmed.isEmpty else { return nil }
        // 允许用户填 https://api.x.com 或 https://api.x.com/v1 两种写法。
        let base = url.path.hasSuffix("/v1") ? url : url.appendingPathComponent("v1")
        return .init(baseURL: base, model: rawModel.trimmed, apiKey: key.trimmed)
    }

    /// 设置页展示用：当前是不是已经能调真模型。
    static var isConfigured: Bool { resolved() != nil }

    // MARK: - 写

    static func save(baseURL: String, model: String, apiKey newKey: String) {
        var values = stored
        values.baseURL = baseURL.trimmed
        values.model = model.trimmed
        let key = newKey.trimmed
        values.keyHint = key.count > 4 ? "••••" + String(key.suffix(4)) : (key.isEmpty ? "" : "已保存")
        stored = values
        apiKey = key
    }

    static func clearAPIKey() {
        apiKey = ""
        var values = stored
        values.keyHint = ""
        stored = values
    }

    // MARK: - 提示词

    /// 系统提示词。逐条对应 PRD 的红线：不代写状态、逾期不可写、写库前必须出卡确认。
    static let systemPrompt = """
    你是 LifeMate，一个帮助用户把「想做的事」变成「真的做了」的生活伴侣。用户用中文交流。

    规则：
    1. 说话短、具体、不催促。每次最多三段，不用感叹号堆情绪，不说「加油」「你可以的」这类空话。
    2. 你不能直接改用户的任何状态。需要落库时，在回复末尾追加一个 ```json 代码块，界面会渲染成确认卡，由用户点确认后才写入。
    3. 「逾期」不是可写入的值，它由截止时间算出来。用户要求标记逾期时，解释这一点并建议改期。
    4. 中断（很久没做）不等于失败。不提「坚持」「自律」这种词，只描述事实和下一步最小动作。
    5. 不确定用户指哪个目标时，宁可把 goal_id 留空，让界面出候选让用户选。

    草案 JSON 格式（字段可省略，只写你确定的）：
    ```json
    {"kind":"action|recovery|goal","title":"卡片标题","goal_id":"已有目标id或省略","goal_title":"新建目标名","task_id":"任务id或省略","duration_minutes":15,"note":"一句话说明"}
    ```
    """
}

/// 最小 Keychain 读写：一条字符串，`kSecClassGenericPassword`。
enum KeychainValue {

    static func get(service: String, account: String) -> String? {
        var query = base(service: service, account: account)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess,
              let data = item as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    @discardableResult
    static func set(_ value: String, service: String, account: String) -> Bool {
        let data = Data(value.utf8)
        var query = base(service: service, account: account)
        let attributes: [String: Any] = [kSecValueData as String: data,
                                         kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlock]
        let status = SecItemAdd(query.merging(attributes) { _, new in new } as CFDictionary, nil)
        if status == errSecSuccess { return true }
        guard status == errSecDuplicateItem else { return false }
        query = base(service: service, account: account)
        return SecItemUpdate(query as CFDictionary,
                            [kSecValueData as String: data] as CFDictionary) == errSecSuccess
    }

    @discardableResult
    static func delete(service: String, account: String) -> Bool {
        SecItemDelete(base(service: service, account: account) as CFDictionary) == errSecSuccess
    }

    private static func base(service: String, account: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: service,
         kSecAttrAccount as String: account]
    }
}

private let keychainService = "com.lifemate.app.model"
private let keychainAccount = "openai.apikey"
