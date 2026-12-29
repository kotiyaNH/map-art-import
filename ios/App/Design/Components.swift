import SwiftUI

// MARK: - 通用组件（旧 Theme 公开名沿用，Screens 直接取用）
//
// Liquid Glass 全 App 只一处 glassEffect，收在本文件：
// 主按钮（白字胶囊，OrangeButtonSurface 的 glass 分支，tint 随主题
// primaryBg）；iPhone 底栏走原生 TabView 系统 Liquid Glass。
// 其余一律实色：正文卡、步进、分段、工具栏钮不糊玻璃。

extension Notification.Name {
    /// 入口 onOpenURL 转发：object 为打开的 URL，Screens 收到后
    /// 关 sheet 并走 model.openExternalSave(url:)。
    static let mapArtOpenURL = Notification.Name("mapArtOpenURL")
}

/// 胶囊按钮面：白字主操作走原生 Liquid Glass（tint 随主题
/// primaryBg，底衬同色实色保白字对比度），正文按钮实色——
/// 主按钮玻璃面 / 正文按钮实色面，二选一不叠层。
struct OrangeButtonSurface: ViewModifier {
    @Environment(\.themeRevision) private var themeRevision
    let background: Color
    let border: Color
    let glass: Bool
    let pressed: Bool
    @Environment(\.colorScheme) private var colorScheme
    func body(content: Content) -> some View {
        if glass {
            // glassEffect 唯一一处：主按钮，tint = 主题 primaryBg
            let tint = Palette.primaryBg(colorScheme)
            content.background(tint, in: Capsule())
                .glassEffect(.regular.tint(tint).interactive(),
                             in: Capsule())
        } else {
            content
                .background(background.opacity(pressed ? 0.72 : 1),
                            in: Capsule())
                .overlay(Capsule().stroke(border, lineWidth: 1))
        }
    }
}

/// 胶囊按钮样式：高度 48pt（UiSize.button）。foreground 为白即主按钮
/// （玻璃），其余实色。禁用态换实色浅底+次级字、不降整钮透明度，
/// 白字主钮禁用也不会变白字浅底。
struct ProButtonStyle: ButtonStyle {
    @Environment(\.themeRevision) private var themeRevision
    let background: Color
    let foreground: Color
    let border: Color
    var fillWidth = false
    var horizontalPadding: CGFloat = 16
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.colorScheme) private var colorScheme

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: UiSize.body).weight(.semibold))
            .lineLimit(1)
            .minimumScaleFactor(0.8)
            .foregroundStyle(isEnabled
                             ? (foreground == .primary
                                ? Palette.text(colorScheme) : foreground)
                             : Palette.disabledText(colorScheme))
            .padding(.horizontal, horizontalPadding)
            .frame(maxWidth: fillWidth ? .infinity : nil,
                   minHeight: UiSize.button)
            .modifier(OrangeButtonSurface(
                background: isEnabled ? background
                    : Palette.disabledBg(colorScheme),
                border: border,
                glass: isEnabled && foreground == .white,
                pressed: configuration.isPressed))
            .scaleEffect(configuration.isPressed ? 0.97 : 1)
            .animation(.spring(response: 0.28, dampingFraction: 0.8),
                       value: configuration.isPressed)
    }
}

extension View {
    /// 正文实色卡：大圆角连续曲线裁切 + 主题描边（面板 / 画布共用）。
    /// 底色由调用方先铺 Palette.panelBg，卡面不透、橙线从卡后游过。
    func cardStyle(border: Color) -> some View {
        self.clipShape(RoundedRectangle(cornerRadius: UiSize.radius, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: UiSize.radius, style: .continuous)
                .stroke(border, lineWidth: 1))
    }

    /// 栏面透明，让主题线从栏后游过；只留指定边发丝线分层。
    func barSurface(border: Color, edge: Alignment) -> some View {
        self.overlay(alignment: edge) {
            Rectangle().fill(border).frame(height: 1)
        }
    }
}

/// 分段选择行：标签 + 一排等宽胶囊，选中主题主钮白字（玻璃面），
/// 未选中实色。caption 为标签旁小注，unselectedBg 可换未选中底。
struct SegmentedRow<T: Hashable>: View {
    let label: String
    @Binding var selection: T
    let options: [(T, String)]
    var caption: String? = nil
    var unselectedBg: Color? = nil
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.themeRevision) private var themeRevision
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Text(label)
                    .font(.system(size: UiSize.small))
                    .foregroundStyle(Palette.secondaryText(colorScheme))
                if let caption {
                    Text(caption)
                        .font(.system(size: UiSize.small))
                        .foregroundStyle(Palette.secondaryText(colorScheme))
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
            }
            HStack(spacing: 8) {
                ForEach(options, id: \.1) { option in
                    Button {
                        Haptics.selection()
                        selection = option.0
                    } label: {
                        Text(option.1)
                            .font(.system(size: UiSize.body).weight(.semibold))
                            .lineLimit(1)
                            .minimumScaleFactor(0.8)
                            .frame(maxWidth: .infinity, minHeight: UiSize.button)
                    }
                    .buttonStyle(ProButtonStyle(
                        background: selection == option.0
                            ? Palette.primaryBg(colorScheme)
                            : (unselectedBg ?? Palette.fieldBg(colorScheme)),
                        foreground: selection == option.0 ? .white : .primary,
                        border: Palette.borderColor(colorScheme),
                        horizontalPadding: 6))
                    .accessibilityAddTraits(
                        selection == option.0 ? .isSelected : [])
                }
            }
            // 去外层胶囊套娃：每段自带底，外层不再套一圈。
        }
        .animation(reduceMotion ? nil
                   : .spring(response: 0.32, dampingFraction: 0.86),
                   value: selection)
    }
}

/// 步进器：− 数值 ＋，到界禁用（48pt 命中，比系统 Stepper 好按）。
struct CompactStepper: View {
    @Binding var value: Int
    let label: String
    var maxValue: Int = 16
    var unit: String = "块"
    var minValue: Int = 1
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.themeRevision) private var themeRevision

    var body: some View {
        HStack(spacing: 8) {
            Button {
                Haptics.selection()
                value = max(minValue, value - 1)
            } label: {
                Image(systemName: "minus")
                    .font(.system(size: UiSize.body).weight(.semibold))
                    .frame(width: UiSize.button, height: UiSize.button)
            }
            .buttonStyle(ProButtonStyle(
                background: Palette.fieldBg(colorScheme),
                foreground: .primary,
                border: Palette.borderColor(colorScheme),
                horizontalPadding: 0))
            .disabled(value <= minValue)
            .accessibilityLabel("\(label)减少")
            Text("\(value)")
                .font(.system(size: UiSize.body).weight(.semibold))
                .frame(maxWidth: .infinity, minHeight: UiSize.button)
                .background(Palette.fieldBg(colorScheme),
                            in: RoundedRectangle(cornerRadius: 12,
                                                 style: .continuous))
                .accessibilityLabel("\(label) \(value) \(unit)")
            Button {
                Haptics.selection()
                value = min(maxValue, value + 1)
            } label: {
                Image(systemName: "plus")
                    .font(.system(size: UiSize.body).weight(.semibold))
                    .frame(width: UiSize.button, height: UiSize.button)
            }
            .buttonStyle(ProButtonStyle(
                background: Palette.fieldBg(colorScheme),
                foreground: .primary,
                border: Palette.borderColor(colorScheme),
                horizontalPadding: 0))
            .disabled(value >= maxValue)
            .accessibilityLabel("\(label)增加")
        }
    }
}

/// 单一 sheet 体系的弹窗种类（避免多个 presentation 修饰符互相冲突，
/// v0.1.0 真机教训）：完成 / 帮助 / 关于 / 预计 / 去重 / 文件浏览器三开 /
/// 开屏引导 / 设置。
enum InfoSheet: String, Identifiable {
    case done, help, about, estimate, dedup, browserOpenSave, browserOpenImage, browserSave, onboarding, settings, history
    var id: String { rawValue }
}

/// 面板布局三档（按可用宽度，不按设备型号——Split View / Stage Manager
/// 窗口宽度才是真的）：regular 双面板内嵌，medium 右内嵌左抽屉，
/// compact 手机模块化单栏（PhoneModules）。旧版 ≥700pt 就三栏，700pt 时画布只剩约 150pt，是真 bug。
enum PanelLayout: Equatable {
    case compact, medium, regular
    var leftInline: Bool { self == .regular }
    var rightInline: Bool { self != .compact }
    static func forWidth(_ width: CGFloat) -> PanelLayout {
        if width >= 1024 { return .regular }
        if width >= 700 { return .medium }
        return .compact
    }

    /// ±24pt 迟滞版：已在某档时，越过断点 24pt 才换档。
    static func forWidth(_ width: CGFloat,
                         previous: PanelLayout?) -> PanelLayout {
        guard let previous else { return forWidth(width) }
        switch previous {
        case .compact:
            return width >= 724 ? forWidth(width) : .compact
        case .medium:
            if width >= 1048 { return .regular }
            if width < 676 { return .compact }
            return .medium
        case .regular:
            return width < 1000 ? forWidth(width) : .regular
        }
    }
}

/// 主题选择：预设色块行 + 自定义原生 ColorPicker（设置 sheet 与
/// 手机设置页共用）。写 AppStorage themeId / customThemeHex，
/// 根视图同键监听即时全 App 生效；深浅三选与之正交。
/// 色块用圆角方块（不用圆点），选中态 = 主题 accent 粗描边 + 勾。
struct ThemePickerView: View {
    @AppStorage(Palette.themeIdKey) private var themeId = "orange"
    @AppStorage(Palette.customHexKey)
    private var customHex = Palette.defaultCustomHex
    @Environment(\.colorScheme) private var colorScheme
    /// ColorPicker 拖动节流落盘：本地先显，停 300ms 才写
    /// AppStorage，避免拖色时全 App 每帧重派生主题发烫。
    @State private var pendingCustomHex: String?
    @State private var colorWriteTask: Task<Void, Never>?

    private var customColor: Binding<Color> {
        Binding(get: {
            Palette.RGB(hexString: pendingCustomHex ?? customHex)?.color
                ?? Color(rgb: 0x6E7FA8)
        }, set: { newValue in
            let hex = newValue.hexString
            pendingCustomHex = hex
            colorWriteTask?.cancel()
            colorWriteTask = Task {
                try? await Task.sleep(nanoseconds: 300_000_000)
                guard !Task.isCancelled else { return }
                customHex = hex
                themeId = Palette.customThemeId
                pendingCustomHex = nil
            }
        })
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 12) {
                    ForEach(Palette.presets) { preset in
                        presetTile(preset)
                    }
                }
                .padding(.vertical, 2)
            }
            HStack(spacing: 12) {
                ColorPicker("自定义颜色", selection: customColor,
                            supportsOpacity: false)
                    .font(.system(size: UiSize.body))
                    .foregroundStyle(Palette.text(colorScheme))
                    .frame(minHeight: UiSize.button)
                if themeId == Palette.customThemeId {
                    Image(systemName: "checkmark")
                        .font(.system(size: UiSize.body).weight(.semibold))
                        .foregroundStyle(Palette.accent(colorScheme))
                        .accessibilityHidden(true)
                }
            }
            .accessibilityElement(children: .contain)
            .accessibilityAddTraits(themeId == Palette.customThemeId
                                    ? .isSelected : [])
        }
    }

    private func presetTile(_ preset: ThemePreset) -> some View {
        let selected = themeId == preset.id
        let seed = Palette.RGB(hexString: preset.seedHex)?.color
            ?? Palette.terracotta
        return Button {
            Haptics.selection()
            themeId = preset.id
        } label: {
            VStack(spacing: 6) {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(seed)
                    .frame(width: 48, height: 48)
                    .overlay {
                        if selected {
                            Image(systemName: "checkmark")
                                .font(.system(size: UiSize.body)
                                    .weight(.bold))
                                // 勾黑/白取与种子对比高者
                                .foregroundStyle(
                                    Palette.bestCheckColor(
                                        seedHex: preset.seedHex))
                        }
                    }
                    .overlay(RoundedRectangle(cornerRadius: 12,
                                              style: .continuous)
                        .stroke(selected
                                ? Palette.accent(colorScheme)
                                : Palette.borderColor(colorScheme),
                                lineWidth: selected ? 3 : 1))
                Text(preset.name)
                    .font(.system(size: UiSize.small)
                        .weight(selected ? .semibold : .regular))
                    .foregroundStyle(selected
                                     ? Palette.accent(colorScheme)
                                     : Palette.secondaryText(colorScheme))
                    .lineLimit(1)
            }
            .frame(minWidth: 56, minHeight: UiSize.button)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("主题 \(preset.name)")
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}
