import Foundation
import LifeMateKit

/// 只给 Preview 和验收用的假数据后端。
///
/// 它和运行时的区别只有一句话：**不落盘，且永远从样例数据集开始**。
/// 真机跑的是 `LocalBackend`（空库 + 手动 CRUD），装到手机上不会看到这里的任何一行。
///
/// 之所以还留着这个类型而不是让 Preview 直接 new `LocalBackend`：
/// 预览需要一个固定的、六种目标状态与六种任务展示态各覆盖一次的样本，
/// 还需要 `setEmpty` 这种「临时把库清空」的开关来验收空态。
final class MockBackend: LocalBackend, @unchecked Sendable {

    private let anchor: Date

    init(now: Date = Date(), actor: StatusChangeActor = .user) {
        anchor = now
        super.init(store: SampleData.store(clock: RelativeClock(now: now)),
                   persist: false,
                   actor: actor,
                   clock: { now })
    }

    /// 恢复全部样例数据。
    func reset() {
        mutate { $0 = SampleData.store(clock: RelativeClock(now: anchor)) }
    }

    /// 置空 / 恢复数据，用于验收首页 A8、目标页 A9 与目标页空态。
    func setEmpty(_ empty: Bool) {
        guard empty else {
            reset()
            return
        }
        mutate { $0 = .fresh }
    }
}
