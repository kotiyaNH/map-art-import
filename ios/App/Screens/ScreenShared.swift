import SwiftUI

// MARK: - 界面层共享件（从零重写）
//
// 只依赖约定接口：Core 的 MapArtStore（公开 API 沿用旧 Model 同名）、
// AppFiles / Haptics / fmtBytes / PickerPresenter，Design 的 Palette /
// OrangeLinesView / ProButtonStyle（主钮样式，旧 Theme 公开名）。
// 布局档位 PanelLayout / sheet 路由 InfoSheet / 分段与步进控件用 Design 版。

/// 根视图传给各面板的动作包：面板只发意图，呈现/选择器逻辑收在根部。
struct ScreenActions {
    var openSave: () -> Void
    var chooseImageFromLibrary: () -> Void
    var choosePhoto: () -> Void
    var chooseImageFile: () -> Void
    var saveCopy: () -> Void
    var saveCopyToFilesApp: () -> Void
    var shareOutput: () -> Void
    var showDone: () -> Void
    var openSaveFromFilesApp: () -> Void
    var requestClear: () -> Void
}

/// 当前深浅色下的一套颜色（Design Palette 的薄封装，调用处短一点）。
struct Ink {
    let scheme: ColorScheme
    var isDark: Bool { scheme == .dark }
    var window: Color { Palette.windowBg(scheme) }
    var panel: Color { Palette.panelBg(scheme) }
    var canvas: Color { Palette.canvasBg(scheme) }
    var field: Color { Palette.fieldBg(scheme) }
    var border: Color { Palette.borderColor(scheme) }
    var secondary: Color { Palette.secondaryText(scheme) }
    var accent: Color { Palette.accent(scheme) }
    var primary: Color { Palette.primaryBg(scheme) }
    var accentBg: Color { Palette.accentBg(scheme) }
    var amberBg: Color { Palette.amberBg(scheme) }
    var amberText: Color { Palette.amberText(scheme) }
    var danger: Color { Palette.dangerText(scheme) }
    var toolbarBg: Color { Palette.toolbarButtonBg(scheme) }
    /// 文件浏览器侧栏底（与窗口底同色，列表区用面板色分层）。
    var sidebar: Color { Palette.windowBg(scheme) }
    /// 浏览器分隔线：系统 separator，深浅都自然。
    var separator: Color { Color(.separator) }
    var selectedBg: Color { accent.opacity(isDark ? 0.26 : 0.15) }
}

extension View {
    /// sheet 统一呈现：拖拽指示 + 圆角 24。
    func screenSheetChrome(detents: Set<PresentationDetent>) -> some View {
        self.presentationDetents(detents)
            .presentationBackgroundInteraction(
                detents.contains(.medium)
                    ? .enabled(upThrough: .medium) : .automatic)
            .presentationDragIndicator(.visible)
            .presentationCornerRadius(24)
    }
}

// MARK: - 文案小工具

enum ScreenLabels {
    static func quant(_ bits: Int) -> String {
        switch bits {
        case 8: return "原图 · 8bit"
        case 4: return "省体积 · 4bit"
        default: return "均衡 · 5bit"
        }
    }

    static func adapt(_ mode: AdaptMode) -> String {
        switch mode {
        case .crop: return "裁剪填满"
        case .fit: return "留边"
        case .stretch: return "拉伸"
        }
    }

    static func border(_ choice: Int) -> String {
        switch choice {
        case 1: return "黑"
        case 2: return "白"
        default: return "平均色"
        }
    }

    static func backing(_ backing: MapArtEngine.Backing) -> String {
        switch backing {
        case .smoothStone: return "平滑石头"
        case .quartz: return "石英块"
        case .none: return "无"
        }
    }

    /// 地图画编号范围（行-列）：1×1 只写 1-1。
    static func numberingRange(w: Int, h: Int) -> String {
        (w <= 1 && h <= 1) ? "1-1" : "1-1…\(h)-\(w)"
    }

    /// 从右拆 label：最后 specCount 段是规格，前面拼回文件名
    /// （文件名带「 · 」也不切错）。
    static func splitLabel(_ label: String,
                           specCount: Int) -> (name: String, spec: String) {
        let parts = label.components(separatedBy: " · ")
        guard parts.count > specCount else { return (label, "") }
        return (parts.dropLast(specCount).joined(separator: " · "),
                parts.suffix(specCount).joined(separator: " · "))
    }
}

// MARK: - 通用控件

/// Mac 窗口红黄绿三键：纯圆无符号（视觉 12pt、命中 48pt），
/// 只在 iPad 多栏档出现，iPhone 单栏无窗口元素。
struct MacTrafficButton: View {
    let color: Color
    let label: String
    let action: () -> Void

    var body: some View {
        Button {
            Haptics.tap()
            action()
        } label: {
            Circle()
                .fill(color)
                .frame(width: 12, height: 12)
                .frame(width: 28, height: UiSize.button)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .hoverEffect(.highlight)
        .accessibilityLabel(label)
    }
}

enum MacTraffic {
    static let red = Color(rgb: 0xFF5F57)
    static let yellow = Color(rgb: 0xFEBC2E)
    static let green = Color(rgb: 0x28C840)
}

/// 胶囊菜单标签（菜单栏七组 / 选择图片菜单共用形态）。
struct CapsuleMenuLabel: View {
    let ink: Ink
    let title: String
    var symbol: String?
    var horizontalPadding: CGFloat = 14

    var body: some View {
        Group {
            if let symbol {
                Label(title, systemImage: symbol)
            } else {
                Text(title)
            }
        }
        .font(.system(size: UiSize.body).weight(.semibold))
        .foregroundStyle(Color.primary)
        .lineLimit(1)
        .minimumScaleFactor(0.8)
        .padding(.horizontal, horizontalPadding)
        .frame(minHeight: UiSize.button)
        .background(ink.field, in: Capsule())
        .overlay(Capsule().stroke(ink.border, lineWidth: 1))
        .contentShape(Capsule())
    }
}

/// 属性行：标签 + 控件；辅助功能大字号时标签改到控件上方，不挤控件。
struct PropertyRow<Content: View>: View {
    let ink: Ink
    let label: String
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @ViewBuilder let content: () -> Content

    var body: some View {
        if dynamicTypeSize >= .accessibility1 {
            VStack(alignment: .leading, spacing: 8) {
                Text(label)
                    .font(.system(size: UiSize.small))
                    .foregroundStyle(ink.secondary)
                content().frame(maxWidth: .infinity)
            }
        } else {
            HStack(spacing: 12) {
                Text(label)
                    .font(.system(size: UiSize.small))
                    .foregroundStyle(ink.secondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                    .frame(width: 62, alignment: .leading)
                content().frame(maxWidth: .infinity)
            }
        }
    }
}

/// 面板内小注（错误红字/说明灰字）：与属性行标签列对齐，大字号归零。
struct PanelNote: View {
    let ink: Ink
    let text: String
    let color: Color
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        Text(text)
            .font(.system(size: UiSize.small))
            .foregroundStyle(color)
            .padding(.leading, dynamicTypeSize >= .accessibility1 ? 0 : 72)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// 只读数值框（预计/实际增量）。
struct ReadOnlyField: View {
    let ink: Ink
    let text: String

    var body: some View {
        Text(text)
            .font(.system(size: UiSize.small).weight(.medium))
            .lineLimit(1)
            .minimumScaleFactor(0.8)
            .padding(.horizontal, 10)
            .frame(maxWidth: .infinity, minHeight: UiSize.button, alignment: .leading)
            .background(ink.field,
                        in: RoundedRectangle(cornerRadius: 12,
                                             style: .continuous))
    }
}

/// 命名输入框（模板名/画名/结构名共用形态）：聚焦描边变主题色由
/// 调用方传 focused；截断 256 字在绑定层做。
struct NameField: View {
    let ink: Ink
    let placeholder: String
    @Binding var text: String
    var noCapitalize = false

    var body: some View {
        TextField(placeholder, text: $text)
            .textFieldStyle(.plain)
            .font(.system(size: UiSize.body))
            .autocorrectionDisabled()
            .textInputAutocapitalization(noCapitalize ? .never : .sentences)
            .submitLabel(.done)
            .onChange(of: text) { _, value in
                if value.count > 256 { text = String(value.prefix(256)) }
            }
            .padding(.horizontal, 12)
            .frame(minHeight: UiSize.button)
            .background(ink.field,
                        in: RoundedRectangle(cornerRadius: 12,
                                             style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(ink.border, lineWidth: 1))
    }
}

/// 选择图片三来源菜单项（菜单栏/工具栏/左面板/空画布共用）。
struct ImageSourceMenuItems: View {
    let actions: ScreenActions

    var body: some View {
        Group {
            Button { actions.chooseImageFromLibrary() } label: {
                Label("从应用文件区选择", systemImage: "folder")
            }
            Button { actions.choosePhoto() } label: {
                Label("从相册选择", systemImage: "photo.on.rectangle")
            }
            Button { actions.chooseImageFile() } label: {
                Label("从文件选择", systemImage: "doc")
            }
        }
    }
}
