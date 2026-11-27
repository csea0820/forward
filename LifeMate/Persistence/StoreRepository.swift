import Foundation

/// 本地库的落盘位置与读写。
///
/// 为什么是 JSON 而不是 SwiftData：
/// 数据集很小（目标数量级在十几个），要持久化的就是 `Store` 这一棵已装配好的树；
/// 换成 SwiftData 得把展示派生字段再拆一遍表，反而多出一层口径。
/// 将来接服务端时，这一层整体被 HTTP 客户端替换掉，模型不动。
///
/// 三条硬规矩：
/// · 原子写（先写临时文件再 replace），避免中途被杀导致文件半截。
/// · 读失败不炸启动：坏文件改名保留，按全新库继续，界面能察觉。
/// · 写操作全部经由 `LocalBackend` 的持锁路径，这里不自己攒状态。
struct StoreRepository: Sendable {

    /// 数据结构版本。字段口径变了要 bump，并在 `loadOutcome()` 里补迁移。
    static let schemaVersion = 1

    enum LoadOutcome: Sendable {
        /// 还没有本地库 → 首启走引导。
        case absent
        /// 正常读到。
        case loaded(Store)
        /// 文件在但读不出来，已改名保留，按空库继续。
        case corrupted(backup: URL)
    }

    private struct Envelope: Codable {
        let schemaVersion: Int
        let savedAt: Date
        let store: Store
    }

    let directory: URL

    init(directory: URL? = nil) {
        self.directory = directory ?? StoreRepository.defaultDirectory()
    }

    private static func defaultDirectory() -> URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return base.appendingPathComponent("LifeMate/local-store", isDirectory: true)
    }

    var fileURL: URL { directory.appendingPathComponent("store.json") }

    // MARK: - 读

    func load() -> Store? {
        switch loadOutcome() {
        case .loaded(let store): return store
        case .absent, .corrupted: return nil
        }
    }

    func loadOutcome() -> LoadOutcome {
        guard FileManager.default.fileExists(atPath: fileURL.path) else { return .absent }
        do {
            let data = try Data(contentsOf: fileURL)
            let envelope = try LMJSON.decoder.decode(Envelope.self, from: data)
            guard envelope.schemaVersion == Self.schemaVersion else {
                // MVP 只有一个版本；真出现 v2 时在这里逐版本升级，而不是丢数据。
                return .corrupted(backup: try quarantine(reason: "schema"))
            }
            return .loaded(envelope.store)
        } catch {
            let backup = (try? quarantine(reason: "decode")) ?? fileURL
            return .corrupted(backup: backup)
        }
    }

    private func quarantine(reason: String) throws -> URL {
        let stamp = Int(Date().timeIntervalSince1970)
        let backup = directory.appendingPathComponent("store.\(reason).\(stamp).broken.json")
        try FileManager.default.moveItem(at: fileURL, to: backup)
        return backup
    }

    // MARK: - 写

    /// 覆盖写。失败不抛给调用方：本地写盘失败不该让用户刚点完的「完成」报错，
    /// 但必须留下痕迹，让界面有机会说明「这条只存在内存里」。
    @discardableResult
    func save(_ store: Store) -> Bool {
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let envelope = Envelope(schemaVersion: Self.schemaVersion, savedAt: Date(), store: store)
            let data = try LMJSON.encoder.encode(envelope)
            let temp = directory.appendingPathComponent("store.tmp-\(UUID().uuidString)")
            try data.write(to: temp,
                           options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
            if FileManager.default.fileExists(atPath: fileURL.path) {
                _ = try FileManager.default.replaceItemAt(fileURL, withItemAt: temp)
            } else {
                try FileManager.default.moveItem(at: temp, to: fileURL)
            }
            StoreWriteState.shared.record(success: true, message: nil)
            return true
        } catch {
            StoreWriteState.shared.record(success: false, message: error.localizedDescription)
            return false
        }
    }

    /// 清空落盘内容，回到全新用户状态。
    func deleteAll() {
        StoreWriteState.shared.record(success: true, message: nil)
        try? FileManager.default.removeItem(at: fileURL)
    }
}

/// 写盘失败的状态。
///
/// 做成进程级而不是实例级：`LocalBackend` 每次装配都会新建一个 repository，
/// 记在实例上就会在下一次读路径里丢掉，界面再也看不到「刚才那条没存下」。
final class StoreWriteState: @unchecked Sendable {

    static let shared = StoreWriteState()

    private let lock = NSLock()
    private var _failed = false
    private var _message: String?

    /// 最近一次写盘是否失败。界面用它决定是否显示降级提示。
    var failed: Bool { lock.lmWithLock { _failed } }
    var message: String? { lock.lmWithLock { _message } }

    func record(success: Bool, message: String?) {
        lock.lmWithLock {
            _failed = !success
            _message = success ? nil : message
        }
    }
}
