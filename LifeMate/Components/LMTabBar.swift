import SwiftUI

/// 底部四 tab。原型 `tabbar` 区段的等价实现。
///
/// 硬约束：
/// · 一律禁止红点与数字角标（防焦虑红线），本文件不出现 `badge` 相关 API。
/// · 选中 sage、未选中 ink3，颜色只从 `LM.Color` 取。
/// · 高度与内间距固定，页面内容自行给底部留白，不用 safeAreaInset 抢占布局。
struct LMTabBar: View {
    @Binding var selection: Tab

    var body: some View {
        HStack(spacing: 0) {
            ForEach(Tab.allCases) { tab in
                button(for: tab)
            }
        }
        .padding(.top, 8)
        .padding(.bottom, 6)
        .background(LM.Color.card)
        .overlay(alignment: .top) {
            Rectangle()
                .fill(LM.Color.line)
                .frame(height: 1)
        }
    }

    private func button(for tab: Tab) -> some View {
        let isSelected = selection == tab
        return Button {
            selection = tab
        } label: {
            VStack(spacing: 3) {
                Image(systemName: tab.symbol)
                    .font(.system(size: 19, weight: isSelected ? .semibold : .regular))
                Text(tab.title)
                    .font(LM.Font.tag)
            }
            .foregroundStyle(isSelected ? LM.Color.sage : LM.Color.ink3)
            .frame(maxWidth: .infinity)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(tab.title)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

extension Tab {
    /// SF Symbol 取值，与原型 tabbar 图标同语义：首页 / 靶心 / 气泡 / 趋势。
    var symbol: String {
        switch self {
        case .home: return "house"
        case .goals: return "target"
        case .chat: return "bubble.left"
        case .growth: return "chart.line.uptrend.xyaxis"
        }
    }
}
