import SwiftUI

// MARK: - 橙线配色（Design 层唯一配色真源）
//
// 奶油纸 / 暖黑底 + 陶土橙双线 + 深橙主钮白字，深浅两套同名令牌，
// Screens 一律取这里，不再各屏自抄十六进制。玻璃只给承载层且全 App
// 仅两处 glassEffect（主按钮 + 悬浮底栏，见 Components.swift），
// 正文卡实色。旧 Theme 的公开名（Color(rgb:) 等）在此沿用。

extension Color {
    init(rgb: UInt32) {
        self.init(red: Double((rgb >> 16) & 0xFF) / 255,
                  green: Double((rgb >> 8) & 0xFF) / 255,
                  blue: Double(rgb & 0xFF) / 255)
    }
}

/// 尺寸令牌（与安卓 vc26 同口径）：标题20/正文15/小字13，
/// 按钮48、页边24、间距16。Screens 不再各写一套大小。
enum UiSize {
    static let title: CGFloat = 20
    static let body: CGFloat = 15
    static let small: CGFloat = 13
    static let button: CGFloat = 48
    static let page: CGFloat = 24
    static let spacing: CGFloat = 16
    static let radius: CGFloat = 20
}

enum Palette {
    /// 陶土橙：双线、tint、描边基色（深浅同值，靠透明度分层）。
    static let terracotta = Color(rgb: 0xD97757)
    /// 深橙：主按钮底（白字对比度达标），深浅同值。
    static let deepOrange = Color(rgb: 0xB9552F)

    /// 窗口底：浅 #FAF9F5 奶油纸 / 深 #1C1917 暖黑。
    static func windowBg(_ scheme: ColorScheme) -> Color {
        scheme == .dark ? Color(rgb: 0x1C1917) : Color(rgb: 0xFAF9F5)
    }

    /// 正文卡 / 面板：浅白 / 深 #292524，实色不透，橙线从卡后游过。
    static func panelBg(_ scheme: ColorScheme) -> Color {
        scheme == .dark ? Color(rgb: 0x292524) : .white
    }

    /// 画布底：比窗口底沉一档，拼图格浮在其上。
    static func canvasBg(_ scheme: ColorScheme) -> Color {
        scheme == .dark ? Color(rgb: 0x211D1A) : Color(rgb: 0xF3EDE3)
    }

    /// 输入框 / 未选中胶囊底。
    static func fieldBg(_ scheme: ColorScheme) -> Color {
        scheme == .dark ? Color(rgb: 0x332E2A) : Color(rgb: 0xF6F1E8)
    }

    /// 橙调发丝描边（卡、栏、分段共用）。
    static func borderColor(_ scheme: ColorScheme) -> Color {
        terracotta.opacity(scheme == .dark ? 0.28 : 0.22)
    }

    static func secondaryText(_ scheme: ColorScheme) -> Color {
        scheme == .dark ? Color(rgb: 0xB8ADA2) : Color(rgb: 0x6B5D52)
    }

    /// accent 小字：浅底压深一档橙才够对比，深底提亮一档。
    static func accent(_ scheme: ColorScheme) -> Color {
        scheme == .dark ? Color(rgb: 0xE8A87C) : Color(rgb: 0xA84A28)
    }

    /// 主按钮底（深橙，白字走 Liquid Glass tint）。
    static func primaryBg(_ scheme: ColorScheme) -> Color {
        deepOrange
    }

    /// 选中态淡橙底（底栏选中、胶囊选中衬底）。
    static func accentBg(_ scheme: ColorScheme) -> Color {
        accent(scheme).opacity(scheme == .dark ? 0.20 : 0.12)
    }

    static func amberBg(_ scheme: ColorScheme) -> Color {
        scheme == .dark ? Color(rgb: 0x3D3010) : Color(rgb: 0xFDF3D6)
    }

    static func amberText(_ scheme: ColorScheme) -> Color {
        scheme == .dark ? Color(rgb: 0xF5C860) : Color(rgb: 0x7A5206)
    }

    static func dangerText(_ scheme: ColorScheme) -> Color {
        scheme == .dark ? Color(rgb: 0xFF8A80) : Color(rgb: 0xB03A2E)
    }

    /// 禁用态按钮：实色浅底 + 次级字，不降整钮透明度
    /// （白字主钮降透明会变白字浅底看不见，安卓 vc25 旧伤）。
    static func disabledBg(_ scheme: ColorScheme) -> Color {
        scheme == .dark ? Color(rgb: 0x332E2A) : Color(rgb: 0xEDE6DA)
    }
    static func disabledText(_ scheme: ColorScheme) -> Color {
        secondaryText(scheme)
    }

    static func closeRed(_ scheme: ColorScheme) -> Color { dangerText(scheme) }
    static func progress(_ scheme: ColorScheme) -> Color {
        scheme == .dark ? Color(rgb: 0xE8A87C) : Color(rgb: 0xA84A28)
    }

    /// 工具栏实色钮底（白 / 深灰，与面板同档但独立令牌便于单调）。
    static func toolbarButtonBg(_ scheme: ColorScheme) -> Color {
        scheme == .dark ? Color(rgb: 0x332E2A) : .white
    }

    /// 深浅选择：0 跟随系统、1 浅色、2 深色（AppStorage "schemeChoice"）。
    static func preferredScheme(choice: Int) -> ColorScheme? {
        switch choice {
        case 1: return .light
        case 2: return .dark
        default: return nil
        }
    }
}
