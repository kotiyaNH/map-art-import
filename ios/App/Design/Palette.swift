import SwiftUI
import UIKit

// MARK: - 主题配色（Design 层唯一配色真源）
//
// 默认橙线保留原硬编码（奶油纸 / 暖黑 + 陶土橙 + 深橙主钮），零回归；
// 其余预设与自定义色按种子 HSL 派生全套令牌：窗口 / 面板 / 画布 /
// 输入 / 边框 / 选中底 / 主钮 / 玻璃 tint / 正文 / 次级字全部随种子
// 色相轻染，不许只换线和按钮、背景恒暖黑。黑白灰种子饱和度 0，
// 派生面全部真灰（R=G=B）；amber / danger 是语义色，警告红黄不随主题。
// 玻璃只给承载层（主按钮一处 glassEffect，见 Components.swift），
// tint 取 primaryBg；正文卡实色。Screens 一律取这里，不自抄十六进制。
//
// 主题状态：AppStorage "themeId" + "customThemeHex"（设置两处共用
// ThemePickerView 写）。Palette 每次取色读 UserDefaults 当前主题，
// 根视图（入口 + ContentView）同键 @AppStorage 监听，主题一变根部
// 重绘、子视图以新 Ink / Palette 值重求值，全 App 即时生效；
// 不用 .id() 强拆视图树（会丢导航 / sheet / 滚动状态）。
// 深浅三选（schemeChoice）与主题正交，互不影响。

extension Color {
    init(rgb: UInt32) {
        self.init(red: Double((rgb >> 16) & 0xFF) / 255,
                  green: Double((rgb >> 8) & 0xFF) / 255,
                  blue: Double(rgb & 0xFF) / 255)
    }

    /// "#RRGGBB"（ColorPicker 自定义色存 hex 用）。
    var hexString: String {
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        UIColor(self).getRed(&r, green: &g, blue: &b, alpha: &a)
        return String(format: "#%02X%02X%02X",
                      Int((r * 255).rounded()),
                      Int((g * 255).rounded()),
                      Int((b * 255).rounded()))
    }
}

/// 尺寸令牌（与安卓同口径）：标题20/正文15/小字13，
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

/// 主题预设：id 存 AppStorage，seedHex 是派生种子（橙线走硬编码原样）。
struct ThemePreset: Identifiable {
    let id: String
    let name: String
    let seedHex: String
}

/// 主题修订号环境键：根部把 themeId+customHex 注入，凡直接读
/// Palette 静态取色的叶子组件（按钮样式/分段/步进）都读它，
/// 主题一变强制重求值。只靠根部 @AppStorage 重绘不够——子视图
/// 输入值没变时 SwiftUI 会跳过其 body，颜色停在旧主题，
/// 非得再切深浅（环境变化）才刷新（build31 根治）。
struct ThemeRevisionKey: EnvironmentKey {
    static let defaultValue = ""
}

extension EnvironmentValues {
    var themeRevision: String {
        get { self[ThemeRevisionKey.self] }
        set { self[ThemeRevisionKey.self] = newValue }
    }
}

enum Palette {
    static let themeIdKey = "themeId"
    static let customHexKey = "customThemeHex"
    static let customThemeId = "custom"
    static let defaultCustomHex = "#6E7FA8"

    static let presets: [ThemePreset] = [
        ThemePreset(id: "orange", name: "橙线", seedHex: "#D97757"),
        ThemePreset(id: "mono", name: "黑白灰", seedHex: "#808080"),
        ThemePreset(id: "waterlily", name: "睡莲", seedHex: "#6E7FA8"),
        ThemePreset(id: "mist", name: "雾蓝", seedHex: "#7FA3B8"),
        ThemePreset(id: "willow", name: "柳绿", seedHex: "#6F9273"),
        ThemePreset(id: "sakura", name: "樱粉", seedHex: "#C98A96"),
    ]

    /// 陶土橙：橙线预设的双线 / tint / 描边基色（深浅同值）。
    static let terracotta = Color(rgb: 0xD97757)
    /// 深橙：橙线预设主按钮底（白字对比度 4.77），深浅同值。
    static let deepOrange = Color(rgb: 0xB9552F)

    // MARK: 当前主题

    static var currentThemeId: String {
        UserDefaults.standard.string(forKey: themeIdKey) ?? "orange"
    }

    static var currentCustomHex: String {
        UserDefaults.standard.string(forKey: customHexKey)
            ?? defaultCustomHex
    }

    /// 当前种子色（与深浅无关，入口 tint 用；橙线即陶土橙）。
    static var seedColor: Color {
        tokens(.light).line.color
    }

    // MARK: 令牌（签名沿用旧版，调用点自动跟随主题）

    /// 窗口底：橙线浅 #FAF9F5 奶油纸 / 深 #1C1917 暖黑；
    /// 派生浅 L≈97% 轻染 / 深 L≈9% 轻染。
    static func windowBg(_ scheme: ColorScheme) -> Color {
        tokens(scheme).window.color
    }

    /// 正文卡 / 面板：实色不透，线条从卡后游过。
    static func panelBg(_ scheme: ColorScheme) -> Color {
        tokens(scheme).panel.color
    }

    /// 画布底：比窗口底沉一档，拼图格浮在其上。
    static func canvasBg(_ scheme: ColorScheme) -> Color {
        tokens(scheme).canvas.color
    }

    /// 输入框 / 未选中胶囊底。
    static func fieldBg(_ scheme: ColorScheme) -> Color {
        tokens(scheme).field.color
    }

    /// 主题色发丝描边（卡、栏、分段共用，线色低透明度）。
    static func borderColor(_ scheme: ColorScheme) -> Color {
        // alpha 提到 0.45：旧 0.22/0.28 在浅底上几乎看不见分层。
        tokens(scheme).line.color.opacity(0.45)
    }

    /// 色块上的勾选色：黑/白取与底色对比度高者（浅种子白勾看不见）。
    static func bestCheckColor(seedHex: String) -> Color {
        guard let seed = RGB(hexString: seedHex) else { return .white }
        return contrast(RGB(0, 0, 0), seed) >= contrast(RGB(1, 1, 1), seed)
            ? .black : .white
    }

    /// 正文色（随主题轻染；橙线暖墨 / 暖白）。
    static func text(_ scheme: ColorScheme) -> Color {
        tokens(scheme).text.color
    }

    static func secondaryText(_ scheme: ColorScheme) -> Color {
        tokens(scheme).muted.color
    }

    /// accent 小字：迭代调明度至对窗口 / 面板 / 选中底对比度 ≥4.6。
    static func accent(_ scheme: ColorScheme) -> Color {
        tokens(scheme).accent.color
    }

    /// 主按钮底（白字，迭代调明度至白字对比度 ≥4.6；玻璃 tint 同此）。
    static func primaryBg(_ scheme: ColorScheme) -> Color {
        tokens(scheme).primary.color
    }

    /// 选中态淡色底（底栏选中、胶囊选中衬底）。
    static func accentBg(_ scheme: ColorScheme) -> Color {
        accent(scheme).opacity(scheme == .dark ? 0.20 : 0.12)
    }

    // 语义色保留不随主题：警告黄 / 危险红深浅两套固定值。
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
        tokens(scheme).disabled.color
    }
    static func disabledText(_ scheme: ColorScheme) -> Color {
        secondaryText(scheme)
    }

    static func closeRed(_ scheme: ColorScheme) -> Color { dangerText(scheme) }
    static func progress(_ scheme: ColorScheme) -> Color { accent(scheme) }

    /// 工具栏实色钮底（与面板同档，独立令牌便于单调）。
    static func toolbarButtonBg(_ scheme: ColorScheme) -> Color {
        tokens(scheme).toolbar.color
    }

    /// 动态线粗线色（随主题 accent 色相；橙线即陶土橙）。
    static func lineColor(_ scheme: ColorScheme) -> Color {
        tokens(scheme).line.color
    }

    /// 动态线细线色（浅提亮 / 深压暗一档；橙线沿用旧两值）。
    static func lineSoftColor(_ scheme: ColorScheme) -> Color {
        tokens(scheme).lineSoft.color
    }

    /// 深浅选择：0 跟随系统、1 浅色、2 深色（AppStorage "schemeChoice"）。
    static func preferredScheme(choice: Int) -> ColorScheme? {
        switch choice {
        case 1: return .light
        case 2: return .dark
        default: return nil
        }
    }

    // MARK: - 派生引擎

    struct RGB {
        var r: Double, g: Double, b: Double
        var color: Color { Color(red: r, green: g, blue: b) }
        init(_ r: Double, _ g: Double, _ b: Double) {
            self.r = r; self.g = g; self.b = b
        }
        init(hex: UInt32) {
            self.init(Double((hex >> 16) & 0xFF) / 255,
                      Double((hex >> 8) & 0xFF) / 255,
                      Double(hex & 0xFF) / 255)
        }
        /// "#RRGGBB" / "RRGGBB" 解析，非法返回 nil。
        init?(hexString: String) {
            let s = hexString.hasPrefix("#")
                ? String(hexString.dropFirst()) : hexString
            guard s.count == 6, let v = UInt32(s, radix: 16) else {
                return nil
            }
            self.init(hex: v)
        }
    }

    struct Tokens {
        var window, panel, canvas, field, toolbar, disabled: RGB
        var text, muted, accent, primary, line, lineSoft: RGB
    }

    /// 派生结果缓存（键 = 主题 + 自定义 hex + 深浅）：取色只查表，
    /// 无常驻定时器 / 观察者，主题切换时新键算一次。
    private static var cache: [String: Tokens] = [:]
    private static let cacheLock = NSLock()

    private static func tokens(_ scheme: ColorScheme) -> Tokens {
        let id = currentThemeId
        let custom = currentCustomHex
        let key = "\(id)|\(custom)|\(scheme == .dark ? "d" : "l")"
        cacheLock.lock()
        defer { cacheLock.unlock() }
        if let hit = cache[key] { return hit }
        let dark = scheme == .dark
        let result: Tokens
        if id == "orange" {
            result = legacyTokens(dark: dark)
        } else if id == customThemeId {
            result = derive(seed: RGB(hexString: custom)
                                ?? RGB(hexString: defaultCustomHex)!,
                            dark: dark)
        } else if let preset = presets.first(where: { $0.id == id }) {
            result = derive(seed: RGB(hexString: preset.seedHex)!,
                            dark: dark)
        } else {
            result = legacyTokens(dark: dark)
        }
        if cache.count > 32 { cache.removeAll() }
        cache[key] = result
        return result
    }

    /// 橙线预设：现有硬编码原样（正文色为新增暖墨 / 暖白，
    /// 旧版走系统黑白，色相与奶油纸 / 暖黑配套）。
    private static func legacyTokens(dark: Bool) -> Tokens {
        if dark {
            return Tokens(window: RGB(hex: 0x1C1917),
                          panel: RGB(hex: 0x292524),
                          canvas: RGB(hex: 0x211D1A),
                          field: RGB(hex: 0x332E2A),
                          toolbar: RGB(hex: 0x332E2A),
                          disabled: RGB(hex: 0x332E2A),
                          text: RGB(hex: 0xF5EFE8),
                          muted: RGB(hex: 0xBDB1A5),
                          accent: RGB(hex: 0xE8A87C),
                          primary: RGB(hex: 0xB9552F),
                          line: RGB(hex: 0xD97757),
                          lineSoft: RGB(hex: 0xC97B54))
        }
        return Tokens(window: RGB(hex: 0xFAF9F5),
                      panel: RGB(1, 1, 1),
                      canvas: RGB(hex: 0xF3EDE3),
                      field: RGB(hex: 0xF6F1E8),
                      toolbar: RGB(1, 1, 1),
                      disabled: RGB(hex: 0xEDE6DA),
                      text: RGB(hex: 0x26201C),
                      muted: RGB(hex: 0x6B5D52),
                      accent: RGB(hex: 0xA54826),
                      primary: RGB(hex: 0xB9552F),
                      line: RGB(hex: 0xD97757),
                      lineSoft: RGB(hex: 0xE8A87C))
    }

    /// 种子 HSL 派生：面逐档轻染（饱和度封顶，自定义高饱和也不糊面），
    /// accent / 主钮 / 次级字迭代调明度至对比度 ≥4.6（WCAG 相对亮度）。
    /// 黑白灰种子 S=0，全部派生面 R=G=B 真灰。
    private static func derive(seed: RGB, dark: Bool) -> Tokens {
        let (h, s, l) = hsl(of: seed)
        let surf = min(s, 0.45)
        let window, panel, canvas, field, toolbar, disabled, text: RGB
        if dark {
            window = rgb(h: h, s: surf * 0.85, l: 0.09)
            panel = rgb(h: h, s: surf * 0.75, l: 0.15)
            canvas = rgb(h: h, s: surf * 0.85, l: 0.12)
            field = rgb(h: h, s: surf * 0.70, l: 0.19)
            toolbar = field
            disabled = field
            text = rgb(h: h, s: min(s, 0.5) * 0.55, l: 0.93)
        } else {
            window = rgb(h: h, s: surf * 0.80, l: 0.97)
            panel = rgb(h: h, s: surf * 0.85, l: 0.99)
            canvas = rgb(h: h, s: surf * 0.90, l: 0.935)
            field = rgb(h: h, s: surf * 0.75, l: 0.95)
            toolbar = panel
            disabled = rgb(h: h, s: surf * 0.70, l: 0.92)
            text = rgb(h: h, s: min(s, 0.5) * 0.65, l: 0.14)
        }

        let accentS = min(s, 0.65)
        // accent：浅压深 / 深提亮，至对窗口、面板、选中底都 ≥4.6
        var accentL = dark ? clamp(l, 0.45, 0.72) : clamp(l, 0.25, 0.55)
        var accent = rgb(h: h, s: accentS, l: accentL)
        for _ in 0..<240 {
            // selectedBg 是 accent 以 0.12/0.20 叠在 window 或 panel
            // 上，两底都纳入 ensureContrast，目标 ≥4.6。
            let selAlpha = dark ? 0.20 : 0.12
            let bgPanel = composite(accent, alpha: selAlpha, over: panel)
            let bgWindow = composite(accent, alpha: selAlpha, over: window)
            if min(contrast(accent, window), contrast(accent, panel),
                   contrast(accent, bgPanel),
                   contrast(accent, bgWindow)) >= 4.6 { break }
            accentL = clamp(accentL + (dark ? 0.005 : -0.005), 0.02, 0.98)
            accent = rgb(h: h, s: accentS, l: accentL)
        }
        let accentBg = composite(accent, alpha: dark ? 0.20 : 0.12,
                                 over: panel)
        let accentBgWindow = composite(accent,
                                       alpha: dark ? 0.20 : 0.12,
                                       over: window)

        // 主钮底：压深至白字 ≥4.6（深浅同值，玻璃 tint 随之）
        var primaryL = clamp(l, 0.32, 0.62)
        var primary = rgb(h: h, s: accentS, l: primaryL)
        for _ in 0..<240 {
            if contrast(RGB(1, 1, 1), primary) >= 4.6 { break }
            primaryL = clamp(primaryL - 0.005, 0.02, 0.98)
            primary = rgb(h: h, s: accentS, l: primaryL)
        }

        // 次级字：中染起步，迭代至对各面 ≥4.6
        let mutedS = min(s, 0.45) * 0.7
        var mutedL = dark ? 0.70 : 0.38
        var muted = rgb(h: h, s: mutedS, l: mutedL)
        for _ in 0..<240 {
            if min(contrast(muted, window), contrast(muted, panel),
                   contrast(muted, accentBg),
                   contrast(muted, accentBgWindow),
                   contrast(muted, canvas),
                   contrast(muted, field)) >= 4.6 { break }
            mutedL = clamp(mutedL + (dark ? 0.005 : -0.005), 0.02, 0.98)
            muted = rgb(h: h, s: mutedS, l: mutedL)
        }

        let lineS = min(s, 0.70)
        let line = rgb(h: h, s: lineS, l: clamp(l, 0.35, 0.65))
        let lineSoft = rgb(h: h, s: lineS * 0.85,
                           l: dark ? clamp(l - 0.06, 0.30, 0.60)
                                   : clamp(l + 0.14, 0.45, 0.78))
        return Tokens(window: window, panel: panel, canvas: canvas,
                      field: field, toolbar: toolbar, disabled: disabled,
                      text: text, muted: muted, accent: accent,
                      primary: primary, line: line, lineSoft: lineSoft)
    }

    // MARK: HSL / 对比度基础

    private static func clamp(_ v: Double, _ lo: Double,
                              _ hi: Double) -> Double {
        max(lo, min(hi, v))
    }

    private static func hsl(of c: RGB) -> (h: Double, s: Double, l: Double) {
        let mx = max(c.r, c.g, c.b), mn = min(c.r, c.g, c.b)
        let l = (mx + mn) / 2
        if mx == mn { return (0, 0, l) }
        let d = mx - mn
        let s = l > 0.5 ? d / (2 - mx - mn) : d / (mx + mn)
        var h: Double
        if mx == c.r {
            h = (c.g - c.b) / d + (c.g < c.b ? 6 : 0)
        } else if mx == c.g {
            h = (c.b - c.r) / d + 2
        } else {
            h = (c.r - c.g) / d + 4
        }
        return (h / 6, s, l)
    }

    private static func rgb(h: Double, s: Double, l: Double) -> RGB {
        let hh = h - floor(h)
        let ss = clamp(s, 0, 1), ll = clamp(l, 0, 1)
        let chroma = (1 - abs(2 * ll - 1)) * ss
        let x = chroma * (1 - abs((hh * 6).truncatingRemainder(dividingBy: 2) - 1))
        let m = ll - chroma / 2
        let base: (Double, Double, Double)
        switch hh * 6 {
        case ..<1: base = (chroma, x, 0)
        case ..<2: base = (x, chroma, 0)
        case ..<3: base = (0, chroma, x)
        case ..<4: base = (0, x, chroma)
        case ..<5: base = (x, 0, chroma)
        default: base = (chroma, 0, x)
        }
        return RGB(base.0 + m, base.1 + m, base.2 + m)
    }

    private static func luminance(_ c: RGB) -> Double {
        func f(_ v: Double) -> Double {
            v <= 0.03928 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * f(c.r) + 0.7152 * f(c.g) + 0.0722 * f(c.b)
    }

    private static func contrast(_ a: RGB, _ b: RGB) -> Double {
        let la = luminance(a), lb = luminance(b)
        return (max(la, lb) + 0.05) / (min(la, lb) + 0.05)
    }

    private static func composite(_ fg: RGB, alpha: Double,
                                  over bg: RGB) -> RGB {
        RGB(fg.r * alpha + bg.r * (1 - alpha),
            fg.g * alpha + bg.g * (1 - alpha),
            fg.b * alpha + bg.b * (1 - alpha))
    }
}
