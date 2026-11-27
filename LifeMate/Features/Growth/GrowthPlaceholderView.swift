import SwiftUI
import LifeMateKit

/// 成长 Tab —— 占位视图，PRD 未排期，本期只留入口。
///
/// 对应原型：无区段编号（成长页在原型里是「只展示已做成的事」占位）。
/// 本期不做：不做连续天数打卡、不做与他人的比较、不做待办总数。
///
/// TODO(占位): 待成长页 PRD 定稿后接 `GET /v1/growth`，
/// 首版只允许消费 `life_events` 的已确认事实，禁止由缺记录推断情绪。
struct GrowthPlaceholderView: View {
    var body: some View {
        VStack(spacing: LM.Metric.gap) {
            Text("成长")
                .font(LM.Font.navTitle)
                .foregroundStyle(LM.Color.ink)
            Text("占位视图：成长页待排期（原型无对应区段）")
                .font(LM.Font.meta)
                .foregroundStyle(LM.Color.ink3)
                .multilineTextAlignment(.center)
        }
        .padding(LM.Metric.pad)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(LM.Color.bg)
    }
}
