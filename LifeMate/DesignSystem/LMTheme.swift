import SwiftUI
import LifeMateKit

/// 视觉 token，取值来自原型 :root 与《UI交互原型说明》8.3。
/// 视图里禁止出现十六进制字面量，禁止为单个页面另起一套状态色。
enum LM {

    // MARK: 颜色
    enum Color {
        static let bg          = SwiftUI.Color(hex: 0xF7F4EF)
        static let card        = SwiftUI.Color(hex: 0xFFFFFF)
        static let ink         = SwiftUI.Color(hex: 0x33312C)
        static let ink2        = SwiftUI.Color(hex: 0x6E6A61)
        static let ink3        = SwiftUI.Color(hex: 0x9C968A)
        static let line        = SwiftUI.Color(hex: 0x33312C).opacity(0.09)
        static let line2       = SwiftUI.Color(hex: 0x33312C).opacity(0.16)

        static let sage        = SwiftUI.Color(hex: 0x5E7F6C)
        static let amber       = SwiftUI.Color(hex: 0xB9822F)
        static let slateblue   = SwiftUI.Color(hex: 0x4E6E86)
        static let mauve       = SwiftUI.Color(hex: 0x7A6280)

        static let sageSoft    = SwiftUI.Color(hex: 0xE9F0EA)
        static let amberSoft   = SwiftUI.Color(hex: 0xF8EFDF)
        static let blueSoft    = SwiftUI.Color(hex: 0xE7EEF5)
        static let mauveSoft   = SwiftUI.Color(hex: 0xF0EAF5)
        /// 逾期条只用这条中性琥珀描边，不用红色
        static let amberBar    = SwiftUI.Color(hex: 0xE5C089)
        static let neutralSoft = SwiftUI.Color(hex: 0x33312C).opacity(0.06)

        /// 语义色板 token 到实际色值的唯一映射。
        static func resolve(_ token: StatusColor) -> SwiftUI.Color {
            switch token {
            case .sage:       return sage
            case .amber:      return amber
            case .amberQuiet: return amberBar
            case .neutral:    return ink2
            case .slateblue:  return slateblue
            case .mauve:      return mauve
            }
        }

        static func resolveSoft(_ token: StatusColor) -> SwiftUI.Color {
            switch token {
            case .sage:       return sageSoft
            case .amber:      return amberSoft
            case .amberQuiet: return amberSoft
            case .neutral:    return neutralSoft
            case .slateblue:  return blueSoft
            case .mauve:      return mauveSoft
            }
        }
    }

    // MARK: 圆角与间距
    enum Metric {
        static let cardRadius: CGFloat = 16
        static let buttonRadius: CGFloat = 10
        static let sheetRadius: CGFloat = 28
        static let pad: CGFloat = 20
        static let gap: CGFloat = 12
    }

    // MARK: 字体
    enum Font {
        static let greet   = SwiftUI.Font.system(size: 24, weight: .semibold, design: .serif)
        static let navTitle = SwiftUI.Font.system(size: 16, weight: .semibold, design: .serif)
        static let quote   = SwiftUI.Font.system(size: 16, weight: .regular, design: .serif)
        static let cardTitle = SwiftUI.Font.system(size: 15, weight: .medium)
        static let body    = SwiftUI.Font.system(size: 14)
        static let sub     = SwiftUI.Font.system(size: 13)
        static let meta    = SwiftUI.Font.system(size: 12)
        static let tag     = SwiftUI.Font.system(size: 11, weight: .medium)
    }

    enum Shadow {
        static let card = SwiftUI.Color.black.opacity(0.06)
    }
}

/// 状态 chip。同一状态在六处界面必须是同一个文案 + 同一组颜色，
/// 因此只允许通过 StatusChip 渲染，不允许各页面自绘。
struct StatusChip: View {
    let label: String
    let token: StatusColor

    init(_ label: String, _ token: StatusColor) {
        self.label = label
        self.token = token
    }

    var body: some View {
        HStack(spacing: 4) {
            Circle()
                .fill(LM.Color.resolve(token))
                .frame(width: 6, height: 6)
            Text(label)
                .font(LM.Font.tag)
                .foregroundStyle(LM.Color.resolve(token))
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 3)
        .background(LM.Color.resolveSoft(token), in: Capsule())
        .accessibilityLabel("状态：\(label)")
    }
}

extension GoalStatus {
    var chip: StatusChip { StatusChip(displayLabel, colorToken) }
}

extension TaskDisplayStatus {
    var chip: StatusChip { StatusChip(displayLabel, colorToken) }
}

/// 卡片容器，统一阴影与描边。
struct LMCard<Content: View>: View {
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 0) { content }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(LM.Metric.pad)
            .background(LM.Color.card, in: RoundedRectangle(cornerRadius: LM.Metric.cardRadius, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: LM.Metric.cardRadius, style: .continuous)
                .strokeBorder(LM.Color.line, lineWidth: 1))
            .shadow(color: LM.Shadow.card, radius: 12, x: 0, y: 8)
    }
}

/// 主按钮 / 次按钮 / 幽灵按钮，对应原型 .btn / .btn.primary / .btn.ghost
enum LMButtonStyle: String, CaseIterable {
    case primary, secondary, ghost, quiet
}

struct LMButton: View {
    let title: String
    var style: LMButtonStyle = .secondary
    var fullWidth = false
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(LM.Font.body)
                .foregroundStyle(foreground)
                .frame(maxWidth: fullWidth ? .infinity : nil)
                .padding(.horizontal, style == .ghost ? 10 : 16)
                .padding(.vertical, style == .ghost ? 8 : 11)
                .background(background, in: RoundedRectangle(cornerRadius: LM.Metric.buttonRadius, style: .continuous))
                .overlay(borders)
        }
        .buttonStyle(.plain)
    }

    private var foreground: AnyShapeStyle {
        switch style {
        case .primary: return AnyShapeStyle(LM.Color.card)
        case .secondary, .quiet, .ghost: return AnyShapeStyle(LM.Color.ink2)
        }
    }

    private var background: AnyShapeStyle {
        switch style {
        case .primary: return AnyShapeStyle(LM.Color.sage)
        case .secondary, .quiet, .ghost: return AnyShapeStyle(LM.Color.card)
        }
    }

    @ViewBuilder private var borders: some View {
        switch style {
        case .primary:
            RoundedRectangle(cornerRadius: LM.Metric.buttonRadius, style: .continuous)
                .strokeBorder(LM.Color.sage, lineWidth: 1)
        case .secondary:
            RoundedRectangle(cornerRadius: LM.Metric.buttonRadius, style: .continuous)
                .strokeBorder(LM.Color.line2, lineWidth: 1)
        case .quiet, .ghost:
            Color.clear
        }
    }
}

extension Color {
    init(hex: UInt32) {
        self.init(.sRGB,
                  red: Double((hex >> 16) & 0xFF) / 255,
                  green: Double((hex >> 8) & 0xFF) / 255,
                  blue: Double(hex & 0xFF) / 255,
                  opacity: 1)
    }
}
