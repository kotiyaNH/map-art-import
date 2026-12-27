import SwiftUI
import PhotosUI
import UniformTypeIdentifiers
import UIKit
import CryptoKit

struct ContentView: View {
    @StateObject private var model = MapArtModel()
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    // 面板/布局状态
    @State private var showLeft = true
    @State private var showRight = true
    @State private var focusCanvas = false
    @State private var overlayLeft = false
    @State private var overlayRight = false
    // 选中地图块（1 起，列/行）
    @State private var selectedCol = 1
    @State private var selectedRow = 1
    // 画布缩放（捏合真缩放，状态栏显示百分比）
    @State private var zoom: CGFloat = 1
    @State private var baseZoom: CGFloat = 1
    // 深浅色：0 跟随系统 1 浅色 2 深色，持久化冷启动保留
    @AppStorage("schemeChoice") private var schemeChoice = 0
    // 开屏引导首次只自动看一遍，之后只能从设置重看
    @AppStorage("orangeOnboardingSeen") private var onboardingSeen = false
    // 调试二分开关（设置页）：再闪退可当场关橙线/关引导定位
    @AppStorage("debugDisableLines") private var debugDisableLines = false
    @AppStorage("debugDisableOnboarding") private var debugDisableOnboarding = false
    @State private var linesVisible = false
    // 文件浏览器「— 收起」保留位置：记住上次目录，重开回到原处；
    // 持久化，进程被杀重开也还在（失效路径浏览器自己会回默认目录）
    @AppStorage("browserLastDir") private var browserLastDirStorage = ""
    private var browserLastDir: Binding<String?> {
        Binding(get: { browserLastDirStorage.isEmpty ? nil : browserLastDirStorage },
                set: { browserLastDirStorage = $0 ?? "" })
    }
    // 右面板命名输入框焦点（聚焦时描边变主题色）
    // 弹窗：单一 sheet + 单一 alert
    @State private var sheet: InfoSheet?
    @State private var confirmingClear = false
    /// 完成页二次确认：1 直接注入 2 恢复备份（sheet 内单个 alert）。
    @State private var confirmExportAction: Int?

    // MARK: 配色（橙线：奶油纸/暖黑底，陶土橙线，深橙主钮白字）

    private var isDark: Bool { colorScheme == .dark }
    private var windowBg: Color {
        isDark ? Color(rgb: 0x1C1917) : Color(rgb: 0xFAF9F5)
    }
    private var panelBg: Color {
        isDark ? Color(rgb: 0x292524) : Color.white
    }
    private var canvasBg: Color {
        isDark ? Color(rgb: 0x211D1A) : Color(rgb: 0xF3EDE3)
    }
    private var fieldBg: Color {
        isDark ? Color(rgb: 0x332E2A) : Color(rgb: 0xF6F1E8)
    }
    private var borderColor: Color {
        Color(rgb: 0xD97757).opacity(isDark ? 0.28 : 0.22)
    }
    private var secondaryText: Color {
        isDark ? Color(rgb: 0xB8ADA2) : Color(rgb: 0x6B5D52)
    }
    // accent 小字压浅底用深一档橙，对比度才够
    private var accent: Color {
        isDark ? Color(rgb: 0xE8A87C) : Color(rgb: 0xB9552F)
    }
    private var primaryBg: Color { Color(rgb: 0xB9552F) }
    private var accentBg: Color { accent.opacity(isDark ? 0.20 : 0.12) }
    private var amberBg: Color { isDark ? Color(rgb: 0x3D3010) : Color(rgb: 0xFDF3D6) }
    private var amberText: Color { isDark ? Color(rgb: 0xF5C860) : Color(rgb: 0x7A5206) }
    private var dangerText: Color { isDark ? Color(rgb: 0xFF6961) : Color(rgb: 0xC81E1E) }
    private var toolbarButtonBg: Color {
        isDark ? Color(rgb: 0x332E2A) : Color.white
    }

    private var preferredScheme: ColorScheme? {
        switch schemeChoice {
        case 1: return .light
        case 2: return .dark
        default: return nil
        }
    }

    // MARK: 主体

    var body: some View {
        GeometryReader { geo in
            let layout = PanelLayout.forWidth(geo.size.width)
            // 矮窗口（Stage Manager / 分屏横置）：状态栏先让位给画布，
            // 信息在工具栏预计增量和右面板里都有，不丢功能
            let compactHeight = geo.size.height < 560
            ZStack {
                windowBg.ignoresSafeArea()
                if !debugDisableLines {
                    OrangeLinesView().ignoresSafeArea()
                        .opacity(linesVisible ? 1 : 0)
                }
                VStack(spacing: 0) {
                    titleBar(layout: layout)
                    if !focusCanvas {
                        menuBar(layout: layout)
                        toolBar(layout: layout)
                    }
                    mainArea(layout: layout, size: geo.size)
                    if !compactHeight {
                        statusBar(layout: layout)
                    }
                }
            }
            .animation(.spring(response: 0.38, dampingFraction: 0.88),
                       value: overlayLeft)
            .animation(.spring(response: 0.38, dampingFraction: 0.88),
                       value: overlayRight)
            .animation(.spring(response: 0.38, dampingFraction: 0.88),
                       value: focusCanvas)
            .safeAreaInset(edge: .bottom, spacing: 0) {
                if layout == .compact && !focusCanvas {
                    bottomNav(layout: layout)
                }
            }
        }
        .tint(accent)
        .preferredColorScheme(preferredScheme)
        // 状态栏永远显示，不隐藏。
        .statusBarHidden(false)
        .onOpenURL { url in
            sheet = nil
            model.openExternalSave(url: url)
        }
        .overlay { busyOverlay }
        .alert(alertTitle, isPresented: alertBinding) {
            if confirmingClear {
                Button("清空项目", role: .destructive) {
                    confirmingClear = false
                    model.clearProject()
                    selectedCol = 1
                    selectedRow = 1
                    zoom = 1
                    baseZoom = 1
                }
                Button("取消", role: .cancel) { confirmingClear = false }
            } else {
                Button("知道了", role: .cancel) { model.errorMessage = nil }
            }
        } message: {
            Text(alertMessage)
        }
        .sheet(item: $sheet) { item in
            sheetContent(item)
        }
        .task {
            // 橙线延迟 0.3s 淡入：首帧先出静态界面，TimelineView 不抢首帧
            try? await Task.sleep(nanoseconds: 300_000_000)
            withAnimation(.easeIn(duration: 0.6)) { linesVisible = true }
            // 首帧未入窗口层级就呈现 sheet 会触发呈现竞态闪退，等界面站稳再弹
            if !onboardingSeen && !debugDisableOnboarding && sheet == nil {
                try? await Task.sleep(nanoseconds: 600_000_000)
                if !onboardingSeen && !debugDisableOnboarding && sheet == nil {
                    sheet = .onboarding
                }
            }
        }
        .onChange(of: model.step) { _, newStep in
            // 导入成功（模型把 step 置 2）就弹完成信息，内容与旧完成页一致。
            if newStep == 2 {
                Haptics.success()
                sheet = .done
            }
        }
        .onChange(of: model.errorMessage) { _, newValue in
            if newValue != nil { Haptics.error() }
        }
        .onChange(of: model.imageLabel) { _, _ in
            zoom = 1
            baseZoom = 1
        }
        .onChange(of: model.gridW) { _, newValue in
            selectedCol = min(selectedCol, max(1, newValue))
            model.refreshPreview()
        }
        .onChange(of: model.gridH) { _, newValue in
            selectedRow = min(selectedRow, max(1, newValue))
            model.refreshPreview()
        }
        .onChange(of: model.quantBits) { _, _ in model.refreshPreview() }
        .onChange(of: model.adapt) { _, _ in model.refreshPreview() }
        .onChange(of: model.borderChoice) { _, _ in model.refreshPreview() }
        .onChange(of: model.backing) { _, _ in model.refreshPreview() }
        // 预置开关影响预计增量（多一条玩家记录），重算估算
        .onChange(of: model.presetEnabled) { _, _ in model.refreshPreview() }
    }

    private var alertTitle: String { confirmingClear ? "清空当前项目？" : "出问题了" }
    private var alertMessage: String {
        confirmingClear
            ? "已选的存档、图片、导入结果和拼图设置都会清掉，回到初始状态。原存档文件不会被动。"
            : (model.errorMessage ?? "")
    }
    private var alertBinding: Binding<Bool> {
        Binding(get: { confirmingClear || model.errorMessage != nil },
                set: { if !$0 { confirmingClear = false; model.errorMessage = nil } })
    }

    @ViewBuilder
    private var busyOverlay: some View {
        if let message = model.busyMessage {
            ZStack {
                Color.black.opacity(0.35).ignoresSafeArea()
                // 大字号/矮窗口时卡片可滚动，不溢出屏幕
                ScrollView { busyCard(message: message) }
                .padding(32)
            }
        }
    }

    private func busyCard(message: String) -> some View {
        VStack(spacing: 16) {
            Text("处理中").font(.headline)
            HStack(spacing: 14) {
                ProgressView()
                Text(message)
                    .font(.subheadline)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
            }
            if model.busyCancellable {
                Button("取消", role: .cancel) { model.cancelBusy() }
                    .buttonStyle(ProButtonStyle(background: toolbarButtonBg,
                                                foreground: .primary,
                                                border: borderColor))
            }
        }
        .padding(24)
        .frame(maxWidth: 420)
        .background(panelBg,
                    in: RoundedRectangle(cornerRadius: 24, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 24, style: .continuous)
            .stroke(borderColor, lineWidth: 1))
        .shadow(color: .black.opacity(0.22), radius: 24, y: 8)
    }

    // MARK: 标题栏

    private var displayTitle: String {
        if model.sourceImage != nil || model.saveLabel != nil {
            return "地图画导入 · \(model.effectiveArtName)"
        }
        return "地图画导入"
    }

    private func titleBar(layout: PanelLayout) -> some View {
        let canCollapse = layout.leftInline || layout.rightInline
            || overlayLeft || overlayRight
        return HStack(spacing: 10) {
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(LinearGradient(colors: [accent, primaryBg],
                                     startPoint: .topLeading,
                                     endPoint: .bottomTrailing))
                .frame(width: 28, height: 28)
                .overlay(Image(systemName: "map.fill")
                    .font(.subheadline.weight(.bold))
                    .foregroundStyle(.white))
                .shadow(color: accent.opacity(0.35), radius: 5, y: 2)
                .accessibilityHidden(true)
            Text(displayTitle)
                .font(.system(.title3, design: .serif).weight(.semibold))
                .lineLimit(1)
                .minimumScaleFactor(0.75)
                .truncationMode(.middle)
            Spacer(minLength: 4)
            if canCollapse {
                windowButton(symbol: "minus", label: "收起左右面板，只留画布") {
                    focusCanvas = false
                    if layout.leftInline { showLeft = false }
                    if layout.rightInline { showRight = false }
                    overlayLeft = false
                    overlayRight = false
                }
            }
            windowButton(symbol: focusCanvas ? "arrow.down.right.and.arrow.up.left"
                                             : "square",
                         label: focusCanvas ? "退出专注画布，恢复面板" : "专注画布") {
                focusCanvas.toggle()
                overlayLeft = false
                overlayRight = false
                if !focusCanvas {
                    showLeft = true
                    showRight = true
                }
            }
            windowButton(symbol: "xmark", label: "清空当前项目", danger: true) {
                if model.busyMessage == nil {
                    confirmingClear = true
                } else {
                    model.errorMessage = "正在处理中，等它完成再清空项目"
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 6)
        .frame(minHeight: 50)
        .barSurface(border: borderColor, edge: .bottom)
    }

    /// 圆形实色小按钮（视觉 36pt、命中 44pt）。
    private func windowButton(symbol: String, label: String,
                              danger: Bool = false,
                              action: @escaping () -> Void) -> some View {
        Button {
            Haptics.tap()
            action()
        } label: {
            Image(systemName: symbol)
                .font(.footnote.weight(.semibold))
                .foregroundStyle(danger ? dangerText : Color.primary)
                .frame(width: 36, height: 36)
                .background(fieldBg, in: Circle())
                .overlay(Circle().stroke(borderColor, lineWidth: 1))
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }

    // MARK: 悬浮玻璃底栏（iPhone 单栏；iPad 三栏无底栏）

    private func bottomNav(layout: PanelLayout) -> some View {
        GlassEffectContainer(spacing: 8) {
            HStack(spacing: 4) {
                navItem("项目", symbol: "folder",
                        selected: overlayLeft) {
                    toggleLeftPanel(layout: layout)
                }
                navItem("画布", symbol: "map",
                        selected: !overlayLeft && !overlayRight) {
                    Haptics.tap()
                    overlayLeft = false
                    overlayRight = false
                }
                navItem("属性", symbol: "slider.horizontal.3",
                        selected: overlayRight) {
                    toggleRightPanel(layout: layout)
                }
                navItem("设置", symbol: "gearshape", selected: false) {
                    Haptics.tap()
                    sheet = .settings
                }
            }
            .padding(6)
            .glassEffect(.regular.interactive(), in: Capsule())
        }
        .padding(.horizontal, 24)
        .padding(.top, 8)
        .padding(.bottom, 8)
    }

    private func navItem(_ title: String, symbol: String, selected: Bool,
                         action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 2) {
                Image(systemName: symbol)
                    .font(.body.weight(.medium))
                Text(title).font(.caption2.weight(selected ? .semibold : .regular))
            }
            .foregroundStyle(selected ? accent : Color.primary.opacity(0.72))
            .frame(maxWidth: .infinity, minHeight: 48)
            .background(selected ? accentBg : Color.clear, in: Capsule())
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    // MARK: 菜单栏（每项都是真功能）

    private func menuBar(layout: PanelLayout) -> some View {
        // 窄屏 / Split View 下 7 个菜单放不下：横向滚动，不截断不溢出
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                fileMenu
                editMenu
                importMenu
                exportMenu
                viewMenu(layout: layout)
                toolsMenu
                helpMenu
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 5)
        }
        .barSurface(border: borderColor, edge: .bottom)
    }

    private func menuLabel(_ title: String) -> some View {
        Text(title)
            .font(.subheadline.weight(.medium))
            .foregroundStyle(Color.primary)
            .lineLimit(1)
            .padding(.horizontal, 14)
            .frame(minHeight: 44)
            .background(fieldBg, in: Capsule())
            .overlay(Capsule().stroke(borderColor, lineWidth: 1))
            .contentShape(Capsule())
    }

    private var fileMenu: some View {
        Menu {
            Button { openSave() } label: { Label("打开存档…", systemImage: "archivebox") }
            Button { openSaveFromFilesApp() } label: {
                Label("从文件 App 打开存档…", systemImage: "folder")
            }
            Menu("选择图片") {
                Button { chooseImageFromLibrary() } label: {
                    Label("从应用文件区选择", systemImage: "folder")
                }
                Button { choosePhoto() } label: {
                    Label("从相册选择", systemImage: "photo.on.rectangle")
                }
                Button { chooseImageFile() } label: {
                    Label("从文件选择", systemImage: "doc")
                }
            }
            Divider()
            Button(role: .destructive) { confirmingClear = true } label: {
                Label("清空项目…", systemImage: "trash")
            }
                .disabled(model.busyMessage != nil)
        } label: { menuLabel("文件") }
    }

    private var exportMenu: some View {
        Menu {
            Button { saveCopy() } label: {
                Label("保存副本到应用文件区…", systemImage: "square.and.arrow.down")
            }
                .disabled(model.result == nil || model.busyMessage != nil)
            Button { saveCopyToFilesApp() } label: {
                Label("保存到文件 App…", systemImage: "folder")
            }
                .disabled(model.result == nil || model.busyMessage != nil)
            Button { shareOutput() } label: {
                Label("分享新存档", systemImage: "square.and.arrow.up")
            }
                .disabled(model.result == nil || model.busyMessage != nil)
            Divider()
            Button { model.copyTemplateName() } label: {
                Label("复制模板名", systemImage: "doc.on.doc")
            }
            .disabled(model.result == nil)
        } label: { menuLabel("导出") }
    }

    private var editMenu: some View {
        Menu {
            Button { model.rotateImage() } label: {
                Label("旋转 90°", systemImage: "rotate.right")
            }
                .disabled(model.sourceImage == nil || model.rotating
                          || model.busyMessage != nil)
            Button { model.copyTemplateName() } label: {
                Label("复制模板名", systemImage: "doc.on.doc")
            }
            .disabled(model.result == nil)
            Divider()
            Button { model.resetSettings() } label: {
                Label("重置拼图设置", systemImage: "arrow.counterclockwise")
            }
                .disabled(model.busyMessage != nil)
        } label: { menuLabel("编辑") }
    }

    private var importMenu: some View {
        Menu {
            Button { model.doImport() } label: {
                Label("导入生成", systemImage: "square.grid.3x3.fill")
            }
                .disabled(!model.canImport)
            Button { sheet = .done } label: {
                Label("查看导入结果", systemImage: "checkmark.circle")
            }
                .disabled(model.result == nil)
            Divider()
            Button { sheet = .estimate } label: {
                Label("预计增量说明", systemImage: "chart.bar")
            }
        } label: { menuLabel("导入") }
    }

    private func viewMenu(layout: PanelLayout) -> some View {
        Menu {
            Button(leftPanelVisible(layout: layout) ? "隐藏左面板" : "显示左面板") {
                toggleLeftPanel(layout: layout)
            }
            Button(rightPanelVisible(layout: layout) ? "隐藏右面板" : "显示右面板") {
                toggleRightPanel(layout: layout)
            }
            Button(focusCanvas ? "退出专注画布" : "专注画布") {
                focusCanvas.toggle()
                overlayLeft = false
                overlayRight = false
                if !focusCanvas {
                    showLeft = true
                    showRight = true
                }
            }
            Divider()
            schemeButton("跟随系统", choice: 0)
            schemeButton("浅色", choice: 1)
            schemeButton("深色", choice: 2)
            Divider()
            Button("放大画布") { setZoom(zoom * 1.25) }
            Button("缩小画布") { setZoom(zoom / 1.25) }
            Button("缩放 100%") { setZoom(1) }
        } label: { menuLabel("视图") }
    }

    @ViewBuilder
    private func schemeButton(_ title: String, choice: Int) -> some View {
        Button {
            Haptics.selection()
            schemeChoice = choice
        } label: {
            if schemeChoice == choice {
                Label(title, systemImage: "checkmark")
            } else {
                Text(title)
            }
        }
    }

    private var toolsMenu: some View {
        Menu {
            Button { model.applyRecommendedGrid() } label: {
                Label("按图片比例推荐尺寸", systemImage: "aspectratio")
            }
                .disabled(model.sourceImage == nil || model.busyMessage != nil)
            Menu("留边边色") {
                borderButton("平均色", choice: 0)
                borderButton("黑", choice: 1)
                borderButton("白", choice: 2)
            }
            .disabled(model.adapt != .fit)
            Divider()
            Button("清空已选存档与图片") { model.clearSelectedFiles() }
                .disabled((model.saveLabel == nil && model.sourceImage == nil)
                          || model.busyMessage != nil)
            Button { model.refreshPreview() } label: {
                Label("重新计算预览", systemImage: "arrow.clockwise")
            }
                .disabled(model.sourceImage == nil)
            Divider()
            Button { sheet = .dedup } label: {
                Label("去重说明", systemImage: "square.on.square")
            }
        } label: { menuLabel("工具") }
    }

    @ViewBuilder
    private func borderButton(_ title: String, choice: Int) -> some View {
        Button {
            Haptics.selection()
            model.borderChoice = choice
        } label: {
            if model.borderChoice == choice {
                Label(title, systemImage: "checkmark")
            } else {
                Text(title)
            }
        }
    }

    private var helpMenu: some View {
        Menu {
            Button { sheet = .help } label: {
                Label("使用说明", systemImage: "questionmark.circle")
            }
            Button { sheet = .about } label: {
                Label("关于地图画导入", systemImage: "info.circle")
            }
            Divider()
            Button { sheet = .settings } label: {
                Label("设置", systemImage: "gearshape")
            }
            Button { sheet = .onboarding } label: {
                Label("重看开屏引导", systemImage: "play.circle")
            }
        } label: { menuLabel("帮助") }
    }

    // MARK: 工具栏（实色栏 + 胶囊按钮；导入生成/右面板钮固定在滚动区外）

    private func toolBar(layout: PanelLayout) -> some View {
        let isCompact = layout == .compact
        let btnPad: CGFloat = isCompact ? 12 : 16
        let iconPad: CGFloat = isCompact ? 10 : 14
        return HStack(spacing: isCompact ? 6 : 10) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: isCompact ? 6 : 8) {
                    Button {
                        toggleLeftPanel(layout: layout)
                    } label: {
                        Image(systemName: "sidebar.left")
                    }
                    .buttonStyle(ProButtonStyle(background: toolbarButtonBg,
                                                foreground: .primary,
                                                border: borderColor,
                                                horizontalPadding: iconPad))
                    .accessibilityLabel("左面板（项目）")
                    Button { openSave() } label: {
                        Label("打开存档", systemImage: "archivebox")
                    }
                    .buttonStyle(ProButtonStyle(background: primaryBg,
                                                foreground: .white,
                                                border: .clear,
                                                horizontalPadding: btnPad))
                    Menu {
                        Button { chooseImageFromLibrary() } label: {
                            Label("从应用文件区选择", systemImage: "folder")
                        }
                        Button { choosePhoto() } label: {
                            Label("从相册选择", systemImage: "photo.on.rectangle")
                        }
                        Button { chooseImageFile() } label: {
                            Label("从文件选择", systemImage: "doc")
                        }
                    } label: {
                        Label("选择图片", systemImage: "photo")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(Color.primary)
                            .lineLimit(1)
                            .minimumScaleFactor(0.8)
                            .padding(.horizontal, btnPad)
                            .frame(minHeight: 44)
                            .background(fieldBg, in: Capsule())
                            .overlay(Capsule().stroke(borderColor, lineWidth: 1))
                            .contentShape(Capsule())
                    }
                    Button { model.rotateImage() } label: {
                        Label(model.rotating ? "旋转中…" : "旋转 90°",
                              systemImage: "rotate.right")
                    }
                    .buttonStyle(ProButtonStyle(background: toolbarButtonBg,
                                                foreground: .primary,
                                                border: borderColor,
                                                horizontalPadding: btnPad))
                    .disabled(model.sourceImage == nil || model.rotating
                              || model.busyMessage != nil)
                    Button { saveCopy() } label: {
                        Label("保存副本", systemImage: "square.and.arrow.down")
                    }
                    .buttonStyle(ProButtonStyle(background: toolbarButtonBg,
                                                foreground: .primary,
                                                border: borderColor,
                                                horizontalPadding: btnPad))
                    .disabled(model.result == nil || model.busyMessage != nil)
                    Button { shareOutput() } label: {
                        Label("分享", systemImage: "square.and.arrow.up")
                    }
                    .buttonStyle(ProButtonStyle(background: toolbarButtonBg,
                                                foreground: .primary,
                                                border: borderColor,
                                                horizontalPadding: btnPad))
                    .disabled(model.result == nil || model.busyMessage != nil)
                }
                .padding(.vertical, 2)
                .padding(.horizontal, 2)
            }
            // 导入生成 + 右面板钮固定在滚动区外：iPhone 窄屏不用横滑找
            Button { model.doImport() } label: {
                Label(isCompact ? "导入" : "导入生成",
                      systemImage: "square.grid.3x3.fill")
            }
            .buttonStyle(ProButtonStyle(background: primaryBg,
                                        foreground: .white,
                                        border: .clear,
                                        horizontalPadding: btnPad))
            .disabled(!model.canImport)
            .accessibilityLabel("导入生成")
            Button {
                toggleRightPanel(layout: layout)
            } label: {
                Image(systemName: "sidebar.right")
            }
            .buttonStyle(ProButtonStyle(background: toolbarButtonBg,
                                        foreground: .primary,
                                        border: borderColor,
                                        horizontalPadding: iconPad))
            .accessibilityLabel("右面板（属性）")
            if layout != .compact {
            VStack(alignment: .trailing, spacing: 0) {
                Text("预计增量")
                    .font(.caption2)
                    .foregroundStyle(secondaryText)
                Text(model.estimate < 0 ? "—" : "+\(fmtBytes(model.estimate))")
                    .font(.headline)
                    .foregroundStyle(accent)
                    .lineLimit(1)
            }
            .fixedSize()
            .accessibilityElement(children: .combine)
            .accessibilityLabel(model.estimate < 0
                                ? "预计增量未计算"
                                : "预计增量加 \(fmtBytes(model.estimate))")
            }
        }
        .padding(.horizontal, isCompact ? 8 : 12)
        .padding(.vertical, 6)
        .barSurface(border: borderColor, edge: .bottom)
    }

    // MARK: 主区域：三档布局（内嵌面板 / 抽屉），画布优先

    private func leftPanelVisible(layout: PanelLayout) -> Bool {
        layout.leftInline ? (showLeft && !focusCanvas) : overlayLeft
    }
    private func rightPanelVisible(layout: PanelLayout) -> Bool {
        layout.rightInline ? (showRight && !focusCanvas) : overlayRight
    }
    private func toggleLeftPanel(layout: PanelLayout) {
        Haptics.tap()
        if layout.leftInline {
            focusCanvas = false
            showLeft.toggle()
        } else {
            overlayLeft.toggle()
            if overlayLeft { overlayRight = false }
        }
    }
    private func toggleRightPanel(layout: PanelLayout) {
        Haptics.tap()
        if layout.rightInline {
            focusCanvas = false
            showRight.toggle()
        } else {
            overlayRight.toggle()
            if overlayRight { overlayLeft = false }
        }
    }

    private func mainArea(layout: PanelLayout, size: CGSize) -> some View {
        // 面板宽度随窗口走但有上下限：大 iPad 面板不无限宽，画布吃掉余量；
        // 刚够内嵌时面板收窄，画布不被挤没
        let leftWidth = min(284, max(240, size.width * 0.24))
        let rightWidth = min(324, max(280, size.width * 0.27))
        let showOverlayLeft = !layout.leftInline && !focusCanvas && overlayLeft
        let showOverlayRight = !layout.rightInline && !focusCanvas && overlayRight
        return ZStack {
            HStack(spacing: 10) {
                if layout.leftInline && showLeft && !focusCanvas {
                    leftPanel
                        .frame(width: leftWidth)
                        .frame(maxHeight: .infinity)
                        .cardStyle(border: borderColor)
                }
                canvasArea
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .cardStyle(border: borderColor)
                if layout.rightInline && showRight && !focusCanvas {
                    rightPanel
                        .frame(width: rightWidth)
                        .frame(maxHeight: .infinity)
                        .cardStyle(border: borderColor)
                }
            }
            .padding(10)
            if showOverlayLeft || showOverlayRight {
                // 遮罩只盖主区域，不蔓延到标题/工具/状态栏
                Color.black.opacity(0.28)
                    .onTapGesture {
                        overlayLeft = false
                        overlayRight = false
                    }
                if showOverlayLeft {
                    HStack(spacing: 0) {
                        leftPanel
                            .frame(width: min(320, size.width * 0.88))
                            .frame(maxHeight: .infinity)
                            .cardStyle(border: borderColor)
                            .shadow(color: .black.opacity(0.30), radius: 22, x: 8)
                            .padding(8)
                        Spacer(minLength: 0)
                    }
                    .accessibilityAddTraits(.isModal)
                }
                if showOverlayRight {
                    HStack(spacing: 0) {
                        Spacer(minLength: 0)
                        rightPanel
                            .frame(width: min(340, size.width * 0.90))
                            .frame(maxHeight: .infinity)
                            .cardStyle(border: borderColor)
                            .shadow(color: .black.opacity(0.30), radius: 22, x: -8)
                            .padding(8)
                    }
                    .accessibilityAddTraits(.isModal)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: 左面板：项目树 + 地图块图层格

    private var leftPanel: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Text("项目")
                    .font(.system(.headline, design: .serif).weight(.semibold))
                    .foregroundStyle(secondaryText)
                VStack(alignment: .leading, spacing: 2) {
                    treeRow(icon: "archivebox",
                            text: model.saveLabel.map {
                                "存档  \(splitLabel($0, specCount: 3).name)"
                            } ?? "存档  未选择",
                            highlighted: model.saveLabel != nil) { openSave() }
                    if let label = model.saveLabel {
                        treeChild(splitLabel(label, specCount: 3).spec)
                    }
                    Menu {
                        Button { chooseImageFromLibrary() } label: {
                            Label("从应用文件区选择", systemImage: "folder")
                        }
                        Button { choosePhoto() } label: {
                            Label("从相册选择", systemImage: "photo.on.rectangle")
                        }
                        Button { chooseImageFile() } label: {
                            Label("从文件选择", systemImage: "doc")
                        }
                    } label: {
                        treeLabel(icon: "photo",
                                  text: model.imageLabel.map {
                                      "图片  \(splitLabel($0, specCount: 1).name)"
                                  } ?? "图片  未选择",
                                  highlighted: model.sourceImage != nil)
                    }
                    if let label = model.imageLabel {
                        treeChild(splitLabel(label, specCount: 1).spec)
                    }
                    treeGroupTitle("拼图设置")
                    treeChild("尺寸  \(model.gridW) × \(model.gridH)")
                    treeChild("画质  \(quantLabel(model.quantBits))")
                    treeChild("适配  \(adaptLabel(model.adapt))"
                              + (model.adapt == .fit
                                 ? " · 边色\(borderLabel(model.borderChoice))" : ""))
                    treeChild("背板  \(backingLabel(model.backing))")
                    treeChild(model.presetEnabled
                              ? "背包预置  \(MapArtEngine.InventoryPreset.label(for: model.presetBlockId)) · \(MapArtEngine.InventoryPreset.slotLabel(model.presetSlot)) ×\(model.presetCount)"
                              : "背包预置  关")
                    treeGroupTitle("命名")
                    treeChild("模板  \(model.normalizedTemplateName)")
                    treeChild("画名  \(model.effectiveArtName) \(numberingRange(w: model.gridW, h: model.gridH))")
                }
                Divider().overlay(borderColor)
                Text("图层 / 地图块")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(secondaryText)
                tileGrid
                Text("已选 \(selectedRow)-\(selectedCol)（行-列）· 第 \(selectedRow) 行第 \(selectedCol) 列")
                    .font(.caption)
                    .foregroundStyle(secondaryText)
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .scrollDismissesKeyboard(.interactively)
        .background(panelBg)
    }

    private func treeLabel(icon: String, text: String, highlighted: Bool) -> some View {
        HStack(spacing: 7) {
            Image(systemName: icon)
                .font(.caption)
                .foregroundStyle(highlighted ? accent : secondaryText)
                .frame(width: 16)
            Text(text)
                .font(.footnote.weight(highlighted ? .semibold : .regular))
                .foregroundStyle(Color.primary)
                .lineLimit(1)
                .truncationMode(.middle)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 8)
        .frame(minHeight: 38)
        .background(highlighted ? accentBg : Color.clear,
                    in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .contentShape(Rectangle())
    }

    private func treeRow(icon: String, text: String, highlighted: Bool,
                         action: @escaping () -> Void) -> some View {
        Button(action: action) {
            treeLabel(icon: icon, text: text, highlighted: highlighted)
        }
        .buttonStyle(.plain)
    }

    private func treeGroupTitle(_ text: String) -> some View {
        HStack(spacing: 7) {
            Image(systemName: "folder")
                .font(.caption)
                .foregroundStyle(secondaryText)
                .frame(width: 16)
            Text(text).font(.footnote)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 8)
        .frame(minHeight: 32)
    }

    private func treeChild(_ text: String) -> some View {
        Text(text)
            .font(.footnote)
            .foregroundStyle(secondaryText)
            .lineLimit(1)
            .truncationMode(.middle)
            .padding(.leading, 31)
            .frame(maxWidth: .infinity, minHeight: 26, alignment: .leading)
    }

    private var tileGrid: some View {
        let gridSpacing: CGFloat = model.gridW > 10 ? 2 : 4
        let showText = model.gridW <= 6
        let corner: CGFloat = model.gridW > 10 ? 3 : 6
        let columns = Array(repeating: GridItem(.flexible(minimum: 8), spacing: gridSpacing),
                            count: max(1, model.gridW))
        return LazyVGrid(columns: columns, spacing: gridSpacing) {
            ForEach(0..<(model.gridW * model.gridH), id: \.self) { index in
                let col = index % model.gridW + 1
                let row = index / model.gridW + 1
                let selected = col == selectedCol && row == selectedRow
                Button {
                    Haptics.selection()
                    withAnimation(.spring(response: 0.3, dampingFraction: 0.85)) {
                        selectedCol = col
                        selectedRow = row
                    }
                } label: {
                    Group {
                        if model.gridW <= 5 {
                            Text(showText ? "\(row)-\(col)" : "")
                                .font(.system(size: 10, weight: selected ? .bold : .regular))
                                .lineLimit(1)
                                .minimumScaleFactor(0.5)
                                .foregroundStyle(selected ? Color.white : Color.primary)
                                .frame(maxWidth: .infinity, minHeight: 44)
                        } else {
                            Text(showText ? "\(row)-\(col)" : "")
                                .font(.system(size: 9, weight: selected ? .bold : .regular))
                                .lineLimit(1)
                                .minimumScaleFactor(0.5)
                                .foregroundStyle(selected ? Color.white : Color.primary)
                                .frame(maxWidth: .infinity, maxHeight: .infinity)
                                .aspectRatio(1, contentMode: .fit)
                        }
                    }
                    .background(selected ? primaryBg
                                : accent.opacity(0.16 + 0.07 * Double((col + row) % 3)),
                                in: RoundedRectangle(cornerRadius: corner, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: corner, style: .continuous)
                        .stroke(selected ? accent : borderColor,
                                lineWidth: selected ? 2 : (model.gridW > 10 ? 0.5 : 1)))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("地图块 \(row)-\(col)")
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
    }

    // MARK: 中间画布：标尺 + 最近邻预览 + 捏合缩放

    private var canvasArea: some View {
        VStack(spacing: 0) {
            GeometryReader { scrollGeo in
                canvasScroll(size: scrollGeo.size)
                    .frame(width: scrollGeo.size.width, height: scrollGeo.size.height)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            Text(canvasCaption)
                .font(.caption)
                .foregroundStyle(secondaryText)
                .lineLimit(2)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 14)
                .padding(.vertical, 7)
                .barSurface(border: borderColor, edge: .top)
        }
        .background(canvasBg)
    }

    private var canvasCaption: String {
        if model.sourceImage == nil {
            return "打开存档、选择图片后在这里预览拼图 · 默认另外导出，原存档不动"
        }
        if model.saveLabel == nil {
            return "预览与游戏内像素一致 · 最近邻渲染 · 还差一步：打开存档"
        }
        return "预览与游戏内像素一致 · 最近邻渲染 · \(model.gridW) × \(model.gridH) 块 · 每块 128×128 · 点预览选块，捏合缩放"
    }

    @ViewBuilder
    private func canvasScroll(size: CGSize) -> some View {
        if let preview = model.processedImage {
            let pixelW = CGFloat(preview.cgImage?.width ?? model.gridW * 128)
            let pixelH = CGFloat(preview.cgImage?.height ?? model.gridH * 128)
            let aspect = pixelW / max(pixelH, 1)
            // 适配画布（已扣除说明栏，仅留标尺与边距），再乘缩放倍数；超出部分滚动查看。
            let fit = fitSize(aspect: aspect, in: size)
            let displayW = fit.width * zoom
            let displayH = fit.height * zoom
            // 标尺按预览图本身的块数（设置刚改、预览重算中时旧图块数才是真的）
            let previewBlocksW = max(1, Int(pixelW) / 128)
            let previewBlocksH = max(1, Int(pixelH) / 128)
            let needsScroll = zoom > 1.01
                || displayW + 68 > size.width
                || displayH + 58 > size.height
            ScrollView([.horizontal, .vertical], showsIndicators: needsScroll) {
                VStack(alignment: .leading, spacing: 4) {
                    topRuler(width: displayW, blocks: previewBlocksW)
                        .padding(.leading, 32)
                    HStack(alignment: .top, spacing: 4) {
                        leftRuler(height: displayH, blocks: previewBlocksH)
                            .frame(width: 28)
                        previewImage(preview, width: displayW, height: displayH)
                    }
                }
                .padding(.horizontal, 18)
                .padding(.vertical, 16)
                .frame(minWidth: size.width, minHeight: max(0, size.height))
            }
            .scrollDisabled(!needsScroll)
            .simultaneousGesture(magnifyGesture)
        } else if model.sourceImage != nil {
            ScrollView {
            VStack(spacing: 12) {
                if model.busyMessage == nil && !model.rotating {
                    Image(systemName: "exclamationmark.triangle")
                        .font(.system(size: 34))
                        .foregroundStyle(secondaryText)
                    Text("预览还没生成好")
                        .foregroundStyle(secondaryText)
                    Button("重新计算预览") { model.refreshPreview() }
                        .buttonStyle(ProButtonStyle(background: toolbarButtonBg,
                                                    foreground: .primary,
                                                    border: borderColor))
                } else {
                    ProgressView()
                    Text(model.rotating ? "旋转中…" : "预览生成中…")
                        .foregroundStyle(secondaryText)
                }
            }
            .frame(maxWidth: .infinity)
            .padding(24)
            }
        } else {
            emptyCanvas
        }
    }

    /// 预览适配画布的尺寸（留标尺与边距），不含缩放倍数。
    private func fitSize(aspect: CGFloat, in size: CGSize) -> CGSize {
        let availW = max(80, size.width - 72)
        let availH = max(80, size.height - 62)
        var width = min(availW, availH * aspect)
        var height = width / aspect
        if height > availH {
            height = availH
            width = height * aspect
        }
        return CGSize(width: width, height: height)
    }

    private var magnifyGesture: some Gesture {
        MagnifyGesture()
            .onChanged { value in
                zoom = min(4, max(0.5, baseZoom * value.magnification))
            }
            .onEnded { _ in
                baseZoom = zoom
            }
    }

    private func setZoom(_ value: CGFloat) {
        withAnimation(.spring(response: 0.35, dampingFraction: 0.88)) {
            zoom = min(4, max(0.5, value))
        }
        baseZoom = zoom
    }

    private func previewImage(_ image: UIImage, width: CGFloat, height: CGFloat) -> some View {
        // 网格按预览图本身算（像素 = 块数×128）：设置刚改完、预览重算中时，
        // 旧图不能被拉成新比例冒充新设置。
        let pixelW = image.cgImage?.width ?? model.gridW * 128
        let pixelH = image.cgImage?.height ?? model.gridH * 128
        let blocksW = max(1, pixelW / 128)
        let blocksH = max(1, pixelH / 128)
        let cellW = width / CGFloat(blocksW)
        let cellH = height / CGFloat(blocksH)
        return ZStack(alignment: .topLeading) {
            ZStack(alignment: .topLeading) {
                Image(uiImage: image)
                    .interpolation(.none) // 最近邻：像素块分明，与游戏内一致
                    .resizable()
                    .frame(width: width, height: height)
                Canvas { context, canvasSize in
                    let cw = canvasSize.width / CGFloat(blocksW)
                    let ch = canvasSize.height / CGFloat(blocksH)
                    var path = Path()
                    if blocksW > 1 {
                        for i in 1..<blocksW {
                            path.move(to: CGPoint(x: CGFloat(i) * cw, y: 0))
                            path.addLine(to: CGPoint(x: CGFloat(i) * cw, y: canvasSize.height))
                        }
                    }
                    if blocksH > 1 {
                        for i in 1..<blocksH {
                            path.move(to: CGPoint(x: 0, y: CGFloat(i) * ch))
                            path.addLine(to: CGPoint(x: canvasSize.width, y: CGFloat(i) * ch))
                        }
                    }
                    // 白+黑双描边：亮图暗图上网格都看得见
                    context.stroke(path, with: .color(.black.opacity(0.55)), lineWidth: 3)
                    context.stroke(path, with: .color(.white.opacity(0.85)), lineWidth: 1.5)
                }
                .frame(width: width, height: height)
            }
            .clipShape(RoundedRectangle(cornerRadius: 4))
            .overlay(RoundedRectangle(cornerRadius: 4).stroke(borderColor, lineWidth: 1))
            if selectedCol <= blocksW && selectedRow <= blocksH {
                Rectangle()
                    .strokeBorder(Color.white.opacity(0.95), lineWidth: 4)
                    .overlay(Rectangle().strokeBorder(accent, lineWidth: 2))
                    .frame(width: cellW, height: cellH)
                    .offset(x: CGFloat(selectedCol - 1) * cellW,
                            y: CGFloat(selectedRow - 1) * cellH)
                    .allowsHitTesting(false)
            }
        }
        .frame(width: width, height: height)
        .contentShape(Rectangle())
        .onTapGesture(coordinateSpace: .local) { location in
            Haptics.selection()
            // 预览还是旧块数时也不能选出当前网格之外的块
            let maxCol = min(blocksW, max(1, model.gridW))
            let maxRow = min(blocksH, max(1, model.gridH))
            withAnimation(.spring(response: 0.3, dampingFraction: 0.85)) {
                selectedCol = min(maxCol, max(1, Int(location.x / max(cellW, 1)) + 1))
                selectedRow = min(maxRow, max(1, Int(location.y / max(cellH, 1)) + 1))
            }
        }
        .accessibilityLabel("拼图预览，\(blocksW) 列 \(blocksH) 行")
    }

    /// 顶部标尺：刻度按块，数字标块序号（0 起，与预览图一致）。
    private func topRuler(width: CGFloat, blocks: Int) -> some View {
        let blocks = max(1, blocks)
        let labelStep = blocks > 12 ? 4 : (blocks > 6 ? 2 : 1)
        return ZStack(alignment: .topLeading) {
            ForEach(0...blocks, id: \.self) { i in
                let x = width * CGFloat(i) / CGFloat(blocks)
                Rectangle()
                    .fill(Color.primary.opacity(0.6))
                    .frame(width: 1, height: i % labelStep == 0 ? 9 : 5)
                    .offset(x: x - 0.5, y: 13)
                if i % labelStep == 0 || i == blocks {
                    Text("\(i)")
                        .font(.system(size: 10))
                        .lineLimit(1)
                        .minimumScaleFactor(0.75)
                        .foregroundStyle(Color.primary.opacity(0.6))
                        .frame(width: 24, alignment: .center)
                        .offset(x: x - 12, y: 0)
                }
            }
        }
        .frame(width: width, height: 22, alignment: .topLeading)
        .accessibilityHidden(true)
    }

    /// 左侧标尺：刻度按行。
    private func leftRuler(height: CGFloat, blocks: Int) -> some View {
        let blocks = max(1, blocks)
        let labelStep = blocks > 12 ? 4 : (blocks > 6 ? 2 : 1)
        return ZStack(alignment: .topLeading) {
            ForEach(0...blocks, id: \.self) { i in
                let y = height * CGFloat(i) / CGFloat(blocks)
                Rectangle()
                    .fill(Color.primary.opacity(0.6))
                    .frame(width: i % labelStep == 0 ? 9 : 5, height: 1)
                    .offset(x: 19, y: y - 0.5)
                if i % labelStep == 0 || i == blocks {
                    Text("\(i)")
                        .font(.system(size: 10))
                        .lineLimit(1)
                        .minimumScaleFactor(0.75)
                        .foregroundStyle(Color.primary.opacity(0.6))
                        .frame(width: 18, alignment: .trailing)
                        .offset(x: 0, y: y - 6)
                }
            }
        }
        .frame(width: 28, height: height, alignment: .topLeading)
        .accessibilityHidden(true)
    }

    private var emptyCanvas: some View {
        // 大字号/矮窗口时整卡可滚动，不溢出画布
        ScrollView { emptyCanvasCard }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var emptyCanvasCard: some View {
        VStack(spacing: 14) {
            Image(systemName: "map")
                .font(.system(size: 44))
                .foregroundStyle(accent.opacity(0.75))
                .accessibilityHidden(true)
            Text("还没有图片")
                .font(.headline)
            Text("1. 打开存档（网易加密 / 解密 zip / .mcworld 都行，加密的自动解密）\n2. 选择要拼成地图画的图片\n3. 在右面板调尺寸、画质、命名，点「导入生成」")
                .font(.footnote)
                .foregroundStyle(secondaryText)
                .multilineTextAlignment(.center)
            // 窄屏 / 大字号时两按钮上下排，不挤爆
            VStack(spacing: 10) { emptyCanvasButtons }
            if model.saveLabel != nil {
                Label("存档已载入，就差图片了", systemImage: "checkmark.circle.fill")
                    .font(.footnote.weight(.medium))
                    .foregroundStyle(accent)
            }
        }
        .padding(28)
        .frame(maxWidth: 460)
        .background(panelBg,
                    in: RoundedRectangle(cornerRadius: 24, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 24, style: .continuous)
            .strokeBorder(secondaryText.opacity(0.40),
                          style: StrokeStyle(lineWidth: 1.5, dash: [7, 6])))
        .shadow(color: .black.opacity(0.10), radius: 14, y: 5)
        .padding(20)
    }

    @ViewBuilder
    private var emptyCanvasButtons: some View {
        Button { openSave() } label: {
            Label(model.saveLabel == nil ? "打开存档" : "换一个存档",
                  systemImage: "archivebox")
        }
        .buttonStyle(ProButtonStyle(background: primaryBg,
                                    foreground: .white,
                                    border: .clear))
        Menu {
            Button { chooseImageFromLibrary() } label: {
                Label("从应用文件区选择", systemImage: "folder")
            }
            Button { choosePhoto() } label: {
                Label("从相册选择", systemImage: "photo.on.rectangle")
            }
            Button { chooseImageFile() } label: {
                Label("从文件选择", systemImage: "doc")
            }
        } label: {
            Label("选择图片", systemImage: "photo")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(Color.primary)
                .lineLimit(1)
                .padding(.horizontal, 16)
                .frame(minHeight: 44)
                .background(fieldBg, in: Capsule())
                .overlay(Capsule().stroke(borderColor, lineWidth: 1))
                .contentShape(Capsule())
        }
    }

    // MARK: 右属性面板

    private var rightPanel: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                Text("属性")
                    .font(.system(.headline, design: .serif).weight(.semibold))
                    .foregroundStyle(secondaryText)
                propertyRow("宽（块）") { compactStepper(value: $model.gridW, label: "宽") }
                propertyRow("宽滑杆") {
                    Slider(value: Binding(
                        get: { Double(model.gridW) },
                        set: { model.gridW = Int($0.rounded()) }),
                           in: 1...16, step: 1)
                        .tint(accent)
                        .frame(minHeight: 44)
                        .accessibilityLabel("宽滑杆")
                        .accessibilityValue("\(model.gridW) 块")
                }
                propertyRow("高（块）") { compactStepper(value: $model.gridH, label: "高") }
                segmentedRow("画质", selection: $model.quantBits,
                             options: [(8, "原图"), (5, "均衡"), (4, "省体积")],
                             caption: quantLabel(model.quantBits))
                segmentedRow("适配", selection: $model.adapt,
                             options: [(AdaptMode.crop, "裁剪"),
                                       (AdaptMode.fit, "留边"),
                                       (AdaptMode.stretch, "拉伸")])
                if model.adapt == .fit {
                    segmentedRow("边色", selection: $model.borderChoice,
                                 options: [(0, "平均色"), (1, "黑"), (2, "白")])
                }
                segmentedRow("背板", selection: $model.backing,
                             options: [(MapArtEngine.Backing.smoothStone, "平滑石头"),
                                       (MapArtEngine.Backing.quartz, "石英块"),
                                       (MapArtEngine.Backing.none, "无")])
                propertyRow("模板名") {
                    TextField("mapart:海报1", text: $model.templateName)
                        .textFieldStyle(.plain)
                        .font(.callout)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                        .submitLabel(.done)
                        .onChange(of: model.templateName) { _, value in
                            if value.count > 256 {
                                model.templateName = String(value.prefix(256))
                            }
                        }
                        .padding(.horizontal, 12)
                        .frame(minHeight: 44)
                        .background(fieldBg, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .stroke(borderColor, lineWidth: 1))
                }
                if let nameError = model.templateNameError {
                    panelNote(nameError, color: dangerText)
                } else if model.pendingMatches {
                    panelNote("已写入存档副本，再点导入只重新打包", color: secondaryText)
                } else if model.templateNameTaken {
                    panelNote("存档里已有同名模板，换个名字", color: dangerText)
                }
                propertyRow("地图画名") {
                    TextField("海报1", text: $model.artName)
                        .textFieldStyle(.plain)
                        .font(.callout)
                        .autocorrectionDisabled()
                        .submitLabel(.done)
                        .onChange(of: model.artName) { _, value in
                            if value.count > 256 {
                                model.artName = String(value.prefix(256))
                            }
                        }
                        .padding(.horizontal, 12)
                        .frame(minHeight: 44)
                        .background(fieldBg, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .stroke(borderColor, lineWidth: 1))
                }
                panelNote("每张自动编号 \(numberingRange(w: model.gridW, h: model.gridH))（行-列）",
                          color: secondaryText)
                if let nameError = model.artNameError {
                    panelNote(nameError, color: dangerText)
                }
                presetSection
                propertyRow("预计增量") {
                    readOnlyField(model.sourceImage == nil ? "—"
                                  : model.estimate < 0 ? "计算中…"
                                  : "+\(fmtBytes(model.estimate))"
                                  + (model.backing == .none ? "" : "（含背板）"))
                }
                propertyRow("实际增量") {
                    readOnlyField(model.result.map { "+\(fmtBytes($0.dbDeltaBytes))" } ?? "—")
                }
                if let result = model.result {
                    panelNote("地图记录：新建 \(result.newMapCount) 条 · 复用 \(result.reusedMapCount) 条",
                              color: secondaryText)
                    if result.inventoryPreset.enabled {
                        panelNote("背包预置：\(result.inventoryPreset.summary)",
                                  color: result.inventoryPreset.applied
                                      ? secondaryText : amberText)
                    }
                }
                if let missing = missingHint {
                    Text(missing)
                        .font(.footnote.weight(.medium))
                        .foregroundStyle(amberText)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(10)
                        .background(amberBg, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                }
                Button { model.doImport() } label: {
                    Label("导入生成", systemImage: "square.grid.3x3.fill")
                }
                .buttonStyle(ProButtonStyle(background: primaryBg,
                                            foreground: .white,
                                            border: .clear,
                                            fillWidth: true))
                .disabled(!model.canImport)
                Button { saveCopy() } label: {
                    Label(model.exportSaved ? "已保存副本（可再保存）" : "保存副本",
                          systemImage: "square.and.arrow.down")
                }
                .buttonStyle(ProButtonStyle(background: toolbarButtonBg,
                                            foreground: .primary,
                                            border: borderColor,
                                            fillWidth: true))
                .disabled(model.result == nil || model.busyMessage != nil)
                if model.result != nil {
                    Button { sheet = .done } label: {
                        Label("查看完成信息", systemImage: "checkmark.circle")
                    }
                        .buttonStyle(ProButtonStyle(background: toolbarButtonBg,
                                                    foreground: .primary,
                                                    border: borderColor,
                                                    fillWidth: true))
                }
                Text("导入只写存档副本。完成页可选导出格式（网易加密 / 解密 zip / .mcworld，默认跟随导入格式）；默认另外导出、原存档不动，应用文件区的存档也可直接注入（先备份 .bak）。")
                    .font(.caption)
                    .foregroundStyle(secondaryText)
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .scrollDismissesKeyboard(.interactively)
        .background(panelBg)
        .animation(.spring(response: 0.35, dampingFraction: 0.88),
                   value: model.adapt)
    }

    // MARK: 背包预置方块（设置区卡片，预览同款：胶囊选方块 +
    // 36 格点选；组件写法与本页现有行一致，不引入已回退的
    // 闪退嫌疑组件）

    /// 胶囊短名（预览口径）：连锁/循环去掉「方块」才不截断。
    private func presetCapsuleLabel(
        _ block: MapArtEngine.InventoryPreset.HiddenBlock) -> String {
        switch block.id {
        case "minecraft:chain_command_block": return "连锁命令"
        case "minecraft:repeating_command_block": return "循环命令"
        default: return block.label
        }
    }

    private var presetBlockRows:
        [[MapArtEngine.InventoryPreset.HiddenBlock]] {
        let blocks = MapArtEngine.InventoryPreset.hiddenBlocks
        return stride(from: 0, to: blocks.count, by: 3).map {
            Array(blocks[$0..<min($0 + 3, blocks.count)])
        }
    }

    /// 结构名输入框绑定：跟随时显示本次模板名，手改即切不跟随。
    private var presetStructureBinding: Binding<String> {
        Binding(
            get: { model.effectivePresetStructureName },
            set: { newValue in
                model.presetStructureFollowsTemplate = false
                model.presetStructureName = String(newValue.prefix(256))
            })
    }

    private var presetSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .center, spacing: 10) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("背包预置方块")
                        .font(.subheadline.weight(.semibold))
                    Text("开启后导入时写入玩家背包，默认关")
                        .font(.caption)
                        .foregroundStyle(secondaryText)
                }
                Spacer(minLength: 0)
                Toggle("背包预置方块", isOn: $model.presetEnabled)
                    .labelsHidden()
                    .frame(minWidth: 51, minHeight: 44)
                    .accessibilityLabel("背包预置方块开关")
            }
            if model.presetEnabled {
                presetEnabledBody
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(toolbarButtonBg,
                    in: RoundedRectangle(cornerRadius: 16,
                                         style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous)
            .stroke(borderColor, lineWidth: 1))
    }

    @ViewBuilder
    private var presetEnabledBody: some View {
        Text("方块类型")
            .font(.footnote.weight(.semibold))
            .foregroundStyle(secondaryText)
        VStack(spacing: 6) {
            ForEach(Array(presetBlockRows.enumerated()),
                    id: \.offset) { _, row in
                HStack(spacing: 6) {
                    ForEach(row, id: \.id) { block in
                        Button {
                            Haptics.selection()
                            model.presetBlockId = block.id
                        } label: {
                            Text(presetCapsuleLabel(block))
                                .font(.footnote.weight(.semibold))
                                .lineLimit(1)
                                .minimumScaleFactor(0.75)
                                .frame(maxWidth: .infinity, minHeight: 44)
                        }
                        .buttonStyle(ProButtonStyle(
                            background: model.presetBlockId == block.id
                                ? primaryBg : fieldBg,
                            foreground: model.presetBlockId == block.id
                                ? .white : .primary,
                            border: borderColor, horizontalPadding: 4))
                        .accessibilityLabel(
                            "\(block.label)（\(block.id)）")
                        .accessibilityAddTraits(
                            model.presetBlockId == block.id
                                ? .isSelected : [])
                    }
                    ForEach(0..<(3 - row.count), id: \.self) { _ in
                        Color.clear
                            .frame(maxWidth: .infinity, minHeight: 44)
                    }
                }
            }
        }
        if model.presetBlockId == "minecraft:structure_block" {
            VStack(alignment: .leading, spacing: 6) {
                Text("结构名（默认填本次模板名）")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(secondaryText)
                TextField("mapart:海报1", text: presetStructureBinding)
                    .textFieldStyle(.plain)
                    .font(.callout)
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
                    .submitLabel(.done)
                    .padding(.horizontal, 12)
                    .frame(minHeight: 44)
                    .background(fieldBg,
                                in: RoundedRectangle(cornerRadius: 12,
                                                     style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 12,
                                              style: .continuous)
                        .stroke(borderColor, lineWidth: 1))
                HStack(spacing: 10) {
                    Text("跟随模板名")
                        .font(.footnote)
                        .foregroundStyle(secondaryText)
                    Spacer(minLength: 0)
                    Toggle("跟随模板名",
                           isOn: $model.presetStructureFollowsTemplate)
                        .labelsHidden()
                        .frame(minWidth: 51, minHeight: 44)
                        .accessibilityLabel("结构名跟随模板名开关")
                }
                if let nameError = model.presetStructureNameError {
                    Text(nameError)
                        .font(.caption)
                        .foregroundStyle(dangerText)
                }
                Text("预填加载模式，尺寸 \(model.backing == .none ? 1 : 2)×\(model.gridH)×\(model.gridW)（厚×行×列，含背板时厚 2），放下就能加载整面墙。")
                    .font(.caption)
                    .foregroundStyle(secondaryText)
            }
        }
        propertyRow("数量") {
            compactStepper(value: $model.presetCount, label: "数量",
                           maxValue: 64, unit: "个")
        }
        VStack(alignment: .leading, spacing: 6) {
            Text("放进哪一格（点选，背包满也替换该格）")
                .font(.footnote.weight(.semibold))
                .foregroundStyle(secondaryText)
            Text("上 27 格是背包，下 9 格是快捷栏；格子可左右滑动。")
                .font(.caption)
                .foregroundStyle(secondaryText)
            presetSlotGrid
        }
        VStack(alignment: .leading, spacing: 4) {
            Text("\(MapArtEngine.InventoryPreset.slotLabel(model.presetSlot)) · 该格原物品会被替换掉")
                .font(.footnote.weight(.semibold))
            Text("生存模式需创造 / OP 才能使用这些方块。存档没有玩家记录时会跳过预置，导入照常。")
                .font(.caption)
        }
        .foregroundStyle(amberText)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(10)
        .background(amberBg,
                    in: RoundedRectangle(cornerRadius: 12,
                                         style: .continuous))
    }

    /// 36 格点选：每格 44×44pt 命中区，9 列在窄面板里横向
    /// 滚动（不把格子压到 44pt 以下），选中格深橙显方块简称。
    private var presetSlotGrid: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: true) {
                VStack(alignment: .leading, spacing: 6) {
                    presetSlotRow(Array(9..<18))
                    presetSlotRow(Array(18..<27))
                    presetSlotRow(Array(27..<36))
                    Divider().overlay(borderColor)
                    presetSlotRow(Array(0..<9))
                }
                .padding(.vertical, 2)
                .padding(.bottom, 4)
            }
            .onAppear {
                let col = model.presetSlot % 9
                let anchor: UnitPoint = col <= 2 ? .leading : (col >= 6 ? .trailing : .center)
                proxy.scrollTo(model.presetSlot, anchor: anchor)
            }
            .onChange(of: model.presetSlot) { _, slot in
                let col = slot % 9
                let anchor: UnitPoint = col <= 2 ? .leading : (col >= 6 ? .trailing : .center)
                proxy.scrollTo(slot, anchor: anchor)
            }
        }
    }

    private func presetSlotRow(_ slots: [Int]) -> some View {
        HStack(spacing: 6) {
            ForEach(slots, id: \.self) { slot in
                Button {
                    Haptics.selection()
                    model.presetSlot = slot
                } label: {
                    Text(model.presetSlot == slot
                         ? MapArtEngine.InventoryPreset.shortLabel(
                            for: model.presetBlockId)
                         : "\(slot)")
                        .font(model.presetSlot == slot
                              ? .subheadline.weight(.bold)
                              : .footnote)
                        .foregroundStyle(model.presetSlot == slot
                                         ? Color.white : secondaryText)
                        .frame(width: 44, height: 44)
                        .background(model.presetSlot == slot
                                    ? primaryBg : fieldBg,
                                    in: RoundedRectangle(cornerRadius: 10,
                                                         style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 10,
                                                  style: .continuous)
                            .stroke(borderColor, lineWidth: 1))
                        .contentShape(RoundedRectangle(cornerRadius: 10,
                                                       style: .continuous))
                }
                .buttonStyle(.plain)
                .id(slot)
                .accessibilityLabel(
                    MapArtEngine.InventoryPreset.slotLabel(slot))
                .accessibilityAddTraits(model.presetSlot == slot
                                        ? .isSelected : [])
            }
        }
    }

    private var missingHint: String? {
        if model.busyMessage != nil { return nil }
        var missing: [String] = []
        if model.saveLabel == nil { missing.append("打开存档") }
        if model.sourceImage == nil { missing.append("选择图片") }
        if !missing.isEmpty {
            return "还差：" + missing.joined(separator: "、") + "，齐了就能导入生成。"
        }
        if model.rotating { return "正在旋转图片，等一下再导入。" }
        if !model.previewReady { return "预览计算中，算好就能导入生成。" }
        return nil
    }

    private func propertyRow<Content: View>(_ label: String,
                                            @ViewBuilder content: () -> Content) -> some View {
        // 辅助功能大字号时标签改到控件上方，不把控件挤没
        Group {
        if dynamicTypeSize >= .accessibility1 {
            VStack(alignment: .leading, spacing: 6) {
                Text(label)
                    .font(.footnote)
                    .foregroundStyle(secondaryText)
                content()
                    .frame(maxWidth: .infinity)
            }
        } else {
            HStack(spacing: 10) {
                Text(label)
                    .font(.footnote)
                    .foregroundStyle(secondaryText)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                    .frame(width: 62, alignment: .leading)
                content()
                    .frame(maxWidth: .infinity)
            }
        }
        }
    }

    /// 系统分段控件行：标签在上、分段在下，iOS 设置风。
    private func segmentedRow<T: Hashable>(_ label: String,
                                           selection: Binding<T>,
                                           options: [(T, String)],
                                           caption: String? = nil,
                                           unselectedBg: Color? = nil) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Text(label)
                    .font(.footnote)
                    .foregroundStyle(secondaryText)
                if let caption {
                    Text(caption)
                        .font(.caption)
                        .foregroundStyle(secondaryText)
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
            }
            HStack(spacing: 6) {
                ForEach(options, id: \.1) { option in
                    Button {
                        Haptics.selection()
                        selection.wrappedValue = option.0
                    } label: {
                        Text(option.1)
                            .font(.subheadline.weight(.semibold))
                            .lineLimit(1)
                            .minimumScaleFactor(0.8)
                            .frame(maxWidth: .infinity, minHeight: 44)
                    }
                    .buttonStyle(ProButtonStyle(
                        background: selection.wrappedValue == option.0
                            ? primaryBg : (unselectedBg ?? fieldBg),
                        foreground: selection.wrappedValue == option.0 ? .white : .primary,
                        border: borderColor, horizontalPadding: 6))
                }
            }
            .padding(4)
            .background(fieldBg, in: Capsule())
            .overlay(Capsule().stroke(borderColor, lineWidth: 1))
        }
    }

    private func panelNote(_ text: String, color: Color) -> some View {
        Text(text)
            .font(.caption)
            .foregroundStyle(color)
            .padding(.leading, dynamicTypeSize >= .accessibility1 ? 0 : 72)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func readOnlyField(_ text: String) -> some View {
        Text(text)
            .font(.footnote.weight(.medium))
            .lineLimit(1)
            .minimumScaleFactor(0.8)
            .padding(.horizontal, 10)
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .background(fieldBg, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    /// 宽/高步进：− 数值 ＋，1…16，到界禁用（44pt 命中，比系统 Stepper 好按）。
    private func compactStepper(value: Binding<Int>, label: String,
                                maxValue: Int = 16,
                                unit: String = "块") -> some View {
        HStack(spacing: 6) {
            Button {
                Haptics.selection()
                value.wrappedValue = max(1, value.wrappedValue - 1)
            } label: {
                Image(systemName: "minus")
                    .font(.subheadline.weight(.semibold))
                    .frame(width: 44, height: 44)
            }
            .buttonStyle(ProButtonStyle(background: fieldBg,
                                        foreground: .primary,
                                        border: borderColor,
                                        horizontalPadding: 0))
            .disabled(value.wrappedValue <= 1)
            .accessibilityLabel("\(label)减少")
            Text("\(value.wrappedValue)")
                .font(.headline)
                .frame(maxWidth: .infinity, minHeight: 44)
                .background(fieldBg, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .accessibilityLabel("\(label) \(value.wrappedValue) \(unit)")
            Button {
                Haptics.selection()
                value.wrappedValue = min(maxValue, value.wrappedValue + 1)
            } label: {
                Image(systemName: "plus")
                    .font(.subheadline.weight(.semibold))
                    .frame(width: 44, height: 44)
            }
            .buttonStyle(ProButtonStyle(background: fieldBg,
                                        foreground: .primary,
                                        border: borderColor,
                                        horizontalPadding: 0))
            .disabled(value.wrappedValue >= maxValue)
            .accessibilityLabel("\(label)增加")
        }
    }

    // MARK: 底部状态栏

    private func statusBar(layout: PanelLayout) -> some View {
        HStack(spacing: 8) {
            Text(statusText)
                .font(.caption)
                .lineLimit(1)
                .truncationMode(.tail)
            Spacer(minLength: 8)
            Text("缩放 \(Int((zoom * 100).rounded()))%")
                .font(.caption)
                .foregroundStyle(secondaryText)
                .fixedSize()
            Text("坐标 \(selectedRow),\(selectedCol)")
                .font(.caption)
                .foregroundStyle(secondaryText)
                .fixedSize()
            if layout != .compact {
                Text("v\(MapArtModel.appVersion)")
                    .font(.caption)
                    .foregroundStyle(secondaryText)
                    .fixedSize()
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 6)
        .frame(minHeight: 34)
        .barSurface(border: borderColor, edge: .top)
    }

    private var statusText: String {
        if let message = model.busyMessage {
            return "忙碌 · \(message)"
        }
        var parts = ["就绪"]
        if model.saveLabel != nil { parts.append("存档已载入") }
        parts.append("\(model.gridW * model.gridH) 块地图")
        if let result = model.result {
            parts.append("去重后新增 \(result.newMapCount) 块 · 复用 \(result.reusedMapCount) 块")
        } else if model.estimate >= 0 {
            parts.append("预计 +\(fmtBytes(model.estimate))")
        }
        return parts.joined(separator: " · ")
    }

    // MARK: 完成信息 / 说明弹窗（内容与旧完成页一致，不丢）

    @ViewBuilder
    private func sheetContent(_ item: InfoSheet) -> some View {
        switch item {
        case .done: doneSheet
        case .help:
            infoSheet(title: "使用说明", body: helpText)
        case .about:
            infoSheet(title: "关于地图画导入",
                      body: "地图画导入 v\(MapArtModel.appVersion)\n\n把图片拼成地图画墙，写入存档副本，生成结构模板，进游戏用结构方块一次加载整面墙。\n\n三种格式都能打开：网易加密存档（自动解密）、解密 zip、国际版 .mcworld；完成页导出三选一，默认跟随导入格式。默认另外导出、原存档不动；从应用文件区打开的存档可直接注入（先备份 .bak、失败回滚）。")
        case .estimate:
            infoSheet(title: "预计增量说明", body: estimateText)
        case .dedup:
            infoSheet(title: "去重说明", body: dedupText)
        case .onboarding: onboardingSheet
        case .settings: settingsSheet
        case .browserOpenSave:
            FileBrowserView(mode: .openSave, lastDir: browserLastDir,
                            onOpen: { url in
                                sheet = nil
                                model.openLibrarySave(url: url)
                            },
                            onClose: { sheet = nil })
        case .browserOpenImage:
            FileBrowserView(mode: .openImage, lastDir: browserLastDir,
                            onOpen: { url in
                                sheet = nil
                                model.openLibraryImage(url: url)
                            },
                            onClose: { sheet = nil })
        case .browserSave:
            FileBrowserView(mode: .saveCopy, lastDir: browserLastDir,
                            saveSource: model.outputURL,
                            onSaved: { model.exportSaved = true },
                            onSaveToFilesApp: { saveCopyToFilesApp() },
                            onShare: { shareOutput() },
                            onClose: { sheet = nil })
        }
    }

    private var helpText: String {
        """
        1. 打开存档：网易加密存档、解密 zip、国际版 .mcworld 三种都能直接选，按 db 魔数自动识别，网易加密的自动解密（不用先用存档解密）。「打开存档」是应用文件区浏览器（导入过的存档都在里面）；第一次导入外部存档用「文件 → 从文件 App 打开存档」。导入只写副本，导入的副本会存进应用文件区方便下次打开。
        2. 选择图片：应用文件区、相册或文件都可以；图存反了用「旋转 90°」。
        3. 右面板调宽/高（各 1…16 块）、画质、适配、背板，填模板名和地图画名。预览就是游戏内像素（最近邻渲染），点预览或左面板图层格可以选块，捏合缩放画布。需要的话打开「背包预置方块」（默认关）：选隐藏方块、数量和放进背包哪一格，导入时替换塞进玩家背包（该格原物品会被替换掉）；选结构方块时结构名默认跟随本次模板名、预填加载模式和尺寸，进游戏拿出来放下就能加载。存档没有玩家记录时会跳过预置，导入照常，完成页会写明。
        4. 点「导入生成」，完成页选导出格式（网易加密版 / 解密 zip / 国际版 .mcworld，默认跟随导入格式）和写到哪里：默认另外导出（原存档不动，保存到应用文件区「导出」或文件 App，或分享）；从应用文件区打开的存档可直接注入写回原文件（二次确认，注入前自动备份 .bak、校验后原子替换、失败回滚，完成页可恢复备份），外部打开的存档只能另外导出。进游戏用结构方块填模板名加载整面墙（开了背包预置且成功时，背包里已经有预填好的结构方块）。

        文件浏览器：iOS 沙盒限制，只能浏览应用自己的文件区（应用文件区 / 导入的存档 / 导入的图片 / 导出 / 临时区），不能像电脑那样浏览整个设备；外部文件先经系统选择器导入一次，之后都在应用文件区里。

        注意：先在空地试加载确认朝向再正式放，生成位置错了会覆盖那里的方块，游戏里没有撤销；结构方块需要创造 / OP 才能拿。

        界面：标题栏 — 收起左右面板、▢ 专注画布、✕ 清空项目；窄屏用工具栏两侧按钮或「视图」菜单开合面板；深浅色在「视图」菜单切换。拼图设置和命名会自动记住，关掉 App 重开还在（已选存档/图片要重新选，导入过的副本在应用文件区里）。

        图片带透明区域时，透明处导入后会变成黑色（地图画没有透明像素），预览里看到的就是最终效果。

        说明：为排查 iOS 26 启动闪退，当前版本暂未启用外接键盘快捷键与键盘「完成」栏；输入框可通过下滑页面收起键盘。
        """
    }

    private var estimateText: String {
        let current = model.estimate >= 0
            ? "当前设置预计增量 +\(fmtBytes(model.estimate))\(model.backing == .none ? "" : "（含背板）")。"
            : "选好图片后这里会按当前设置算预计增量。"
        return """
        \(current)

        预计增量是导入后存档大约变大的体积，导入前先算体积账：块数越多越大；画质越低（4bit 省体积）每块越小；带背板会多一块结构体积；画面相同的地图块会去重复用，不重复占地方（见「工具 → 去重说明」）。

        这是估算，导入完成后的实际增量会显示在右面板和完成信息里，可以对照。
        """
    }

    private var dedupText: String {
        var text = """
        地图画的每一块都是一条地图记录。画面完全相同的块（比如大片纯色、重复图案）只写一条记录，其余块复用它，所以实际新增的记录数常常比块数少，存档增量也更小。

        导入完成后，右面板、状态栏和完成信息都会显示「新建 / 复用」各多少条。
        """
        if let result = model.result {
            text += "\n\n上次导入：新建 \(result.newMapCount) 条 · 复用 \(result.reusedMapCount) 条。"
        }
        return text
    }

    // MARK: 开屏引导三帧（首次只看一遍，设置可重看）

    private var onboardingSheet: some View {
        ZStack {
            windowBg.ignoresSafeArea()
            OrangeLinesView().ignoresSafeArea()
            VStack(spacing: 16) {
                TabView {
                    onboardingPage(title: "地图画导入",
                                   body: "网易加密、解密 zip、.mcworld\n三种存档自动识别，加密自动解密")
                    onboardingPage(title: "拼成一面墙",
                                   body: "相同地图块只写一次，省体积\n背板可选，模板名进游戏填")
                    onboardingPage(title: "挂进存档",
                                   body: "另外导出不碰原存档；直接注入自动备份\n背包预置结构方块，进游戏直接加载")
                }
                .tabViewStyle(.page(indexDisplayMode: .never))
                Button {
                    onboardingSeen = true
                    sheet = nil
                } label: {
                    Text("开始")
                        .frame(maxWidth: .infinity, minHeight: 52)
                }
                .buttonStyle(ProButtonStyle(background: primaryBg,
                                            foreground: .white,
                                            border: .clear,
                                            fillWidth: true))
                .padding(.horizontal, 24)
                .padding(.bottom, 24)
            }
        }
        .presentationDetents([.large])
        .presentationDragIndicator(.visible)
        .presentationCornerRadius(24)
        .interactiveDismissDisabled(!onboardingSeen)
    }

    private func onboardingPage(title: String, body: String) -> some View {
        VStack(spacing: 12) {
            Spacer()
            Text(title)
                .font(.system(.largeTitle, design: .serif).weight(.semibold))
            Text(body)
                .font(.callout)
                .foregroundStyle(secondaryText)
                .multilineTextAlignment(.center)
                .lineSpacing(5)
            Spacer()
            Spacer()
        }
        .padding(.horizontal, 32)
    }

    // MARK: 设置（深浅、重看引导、说明、版本）

    private var settingsSheet: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    Text("外观")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(secondaryText)
                    segmentedRow("深浅模式",
                                 selection: $schemeChoice,
                                 options: [(0, "跟随系统"), (1, "浅色"),
                                           (2, "深色")])
                    Text("引导")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(secondaryText)
                    Button {
                        sheet = nil
                        DispatchQueue.main.asyncAfter(
                            deadline: .now() + 0.45) {
                            sheet = .onboarding
                        }
                    } label: {
                        Label("重看开屏引导", systemImage: "play.circle")
                    }
                    .buttonStyle(ProButtonStyle(
                        background: toolbarButtonBg, foreground: .primary,
                        border: borderColor, fillWidth: true))
                    Button {
                        sheet = nil
                        DispatchQueue.main.asyncAfter(
                            deadline: .now() + 0.45) {
                            sheet = .help
                        }
                    } label: {
                        Label("使用说明", systemImage: "questionmark.circle")
                    }
                    .buttonStyle(ProButtonStyle(
                        background: toolbarButtonBg, foreground: .primary,
                        border: borderColor, fillWidth: true))
                    Button {
                        sheet = nil
                        DispatchQueue.main.asyncAfter(
                            deadline: .now() + 0.45) {
                            sheet = .about
                        }
                    } label: {
                        Label("关于地图画导入", systemImage: "info.circle")
                    }
                    .buttonStyle(ProButtonStyle(
                        background: toolbarButtonBg, foreground: .primary,
                        border: borderColor, fillWidth: true))
                    Text("调试二分（闪退定位）")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(secondaryText)
                    Toggle("禁用橙线背景", isOn: $debugDisableLines)
                        .tint(accent)
                    Toggle("禁用开屏引导自动弹出",
                           isOn: $debugDisableOnboarding)
                        .tint(accent)
                    Text("地图画导入 v\(MapArtModel.appVersion)")
                        .font(.caption)
                        .foregroundStyle(secondaryText)
                        .frame(maxWidth: .infinity, alignment: .center)
                }
                .padding(24)
            }
            .background(panelBg)
            .navigationTitle("设置")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("关闭") { sheet = nil }
                }
            }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
        .presentationCornerRadius(24)
    }

    private func infoSheet(title: String, body: String) -> some View {
        NavigationStack {
            ScrollView {
                Text(body)
                    .font(.callout)
                    .lineSpacing(5)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(20)
            }
            .background(panelBg)
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("关闭") { sheet = nil }
                }
            }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
        .presentationCornerRadius(24)
    }

    private var doneSheet: some View {
        let innerUnselectedBg: Color = panelBg
        let isInjectMode = model.writeMode == .inject
        return NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    VStack(spacing: 10) {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.system(size: 56))
                            .foregroundStyle(accent)
                        Text("地图画已写入")
                            .font(.title2.weight(.bold))
                        Text("模板名（进游戏填这个）")
                            .font(.footnote).foregroundStyle(secondaryText)
                        Text(model.result?.templateName ?? model.normalizedTemplateName)
                            .font(.title.weight(.bold))
                            .foregroundStyle(accent)
                            .multilineTextAlignment(.center)
                            .lineLimit(3)
                            .minimumScaleFactor(0.6)
                    }
                    .padding(20)
                    .frame(maxWidth: .infinity)
                    .background(accentBg, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                    Button { model.copyTemplateName() } label: {
                        Label(model.copied ? "已复制模板名" : "复制模板名",
                              systemImage: model.copied ? "checkmark" : "doc.on.doc")
                    }
                    .buttonStyle(ProButtonStyle(background: primaryBg,
                                                foreground: .white,
                                                border: .clear,
                                                fillWidth: true))
                    VStack(alignment: .leading, spacing: 6) {
                        Label("先在空地试加载确认朝向，再正式放。",
                              systemImage: "exclamationmark.triangle.fill")
                            .font(.subheadline.weight(.semibold))
                        Text("生成位置错了会覆盖那里的方块，游戏里没有撤销；结构方块需要创造 / OP 才能拿。")
                            .font(.footnote)
                    }
                    .foregroundStyle(amberText)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(14)
                    .background(amberBg, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                    VStack(spacing: 10) {
                        infoRow("地图画",
                                "\(model.resultArtName) · \(model.resultGridW * model.resultGridH) 张"
                                + "（\(numberingRange(w: model.resultGridW, h: model.resultGridH))）")
                        infoRow("背板", backingLabel(model.resultBacking))
                        if let result = model.result {
                            infoRow("体积增量",
                                    model.resultEstimate >= 0
                                    ? "+\(fmtBytes(result.dbDeltaBytes))（预计 +\(fmtBytes(model.resultEstimate))）"
                                    : "+\(fmtBytes(result.dbDeltaBytes))")
                            infoRow("地图记录",
                                    "新建 \(result.newMapCount) 条 · 复用 \(result.reusedMapCount) 条")
                            if result.inventoryPreset.enabled {
                                infoRow("背包预置",
                                        result.inventoryPreset.summary)
                            }
                        } else {
                            infoRow("体积增量", "—")
                        }
                        infoRow("导入格式",
                                model.importFormat?.importLabel ?? "—")
                        infoRow("输出文件", model.plannedOutputName)
                    }
                    .padding(16)
                    .background(fieldBg, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                    // 导出格式三选一（默认跟随导入格式）+ 写到哪里
                    // （默认另外导出；直接注入仅应用文件区文件、二次确认）。
                    // 自研分段按钮，不用系统 Picker（闪退回退项不加回）。
                    VStack(alignment: .leading, spacing: 12) {
                        segmentedRow(
                            "导出格式", selection: $model.exportFormat,
                            options: SaveFormat.allCases.map {
                                ($0, $0.shortLabel)
                            },
                            caption: "默认跟随导入格式",
                            unselectedBg: innerUnselectedBg)
                        Text("\(model.exportFormat.exportLabel) · "
                             + "\(model.exportFormat.exportDetail)")
                            .font(.caption)
                            .foregroundStyle(secondaryText)
                        writeModeRow(unselectedBg: innerUnselectedBg)
                    }
                    .padding(16)
                    .background(fieldBg, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                    if isInjectMode {
                        Button { confirmExportAction = 1 } label: {
                            Label(model.injected
                                  ? "已直接注入（可再注入）"
                                  : "直接注入到原存档",
                                  systemImage: "arrow.down.doc.fill")
                        }
                        .buttonStyle(ProButtonStyle(background: primaryBg,
                                                    foreground: .white,
                                                    border: .clear,
                                                    fillWidth: true))
                        .disabled(!model.canInject
                                  || model.busyMessage != nil
                                  || model.result == nil)
                    }
                    Button { saveCopy() } label: {
                        Label(model.exportSaved ? "已保存新存档（可再保存）" : "保存新存档",
                              systemImage: "square.and.arrow.down")
                    }
                    .buttonStyle(ProButtonStyle(
                        background: isInjectMode ? toolbarButtonBg : primaryBg,
                        foreground: isInjectMode ? .primary : .white,
                        border: isInjectMode ? borderColor : .clear,
                        fillWidth: true))
                    .disabled(model.result == nil || model.busyMessage != nil)
                    Button { shareOutput() } label: {
                        Label(model.shared ? "已分享新存档（可再分享）" : "分享新存档",
                              systemImage: "square.and.arrow.up")
                    }
                    .buttonStyle(ProButtonStyle(background: toolbarButtonBg,
                                                foreground: .primary,
                                                border: borderColor,
                                                fillWidth: true))
                    .disabled(model.result == nil || model.busyMessage != nil)
                    Button { saveCopyToFilesApp() } label: {
                        Label("保存到文件 App", systemImage: "folder")
                    }
                        .buttonStyle(ProButtonStyle(background: toolbarButtonBg,
                                                    foreground: .primary,
                                                    border: borderColor,
                                                    fillWidth: true))
                        .disabled(model.result == nil || model.busyMessage != nil)
                    if model.canInject && model.backupAvailable {
                        Button { confirmExportAction = 2 } label: {
                            Label("恢复备份（.bak）",
                                  systemImage: "arrow.counterclockwise")
                        }
                        .buttonStyle(ProButtonStyle(
                            background: toolbarButtonBg,
                            foreground: .primary,
                            border: borderColor,
                            fillWidth: true))
                        .disabled(model.busyMessage != nil)
                    }
                    if let message = model.exportMessage {
                        Label(message, systemImage: "checkmark.circle.fill")
                            .font(.footnote.weight(.medium))
                            .foregroundStyle(accent)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(12)
                            .background(accentBg, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    }
                    if let exportError = model.exportError {
                        Label(exportError,
                              systemImage: "exclamationmark.triangle.fill")
                            .font(.footnote.weight(.medium))
                            .foregroundStyle(dangerText)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(12)
                            .background(amberBg, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    }
                    if let busy = model.busyMessage {
                        HStack(spacing: 8) {
                            ProgressView()
                            Text(busy).font(.footnote)
                                .foregroundStyle(secondaryText)
                        }
                    }
                    Button("再导入一张（换图 / 改名后继续）") { sheet = nil }
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(accent)
                        .buttonStyle(.plain)
                        .frame(maxWidth: .infinity, minHeight: 44)
                    Text("用法：结构方块填模板名加载。另外导出默认名带「-地图画」，不会覆盖原存档；直接注入会先备份 .bak、校验后原子替换，失败自动回滚。")
                        .font(.footnote).foregroundStyle(secondaryText)
                }
                .padding(20)
            }
            .background(panelBg)
            .navigationTitle("导入完成")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("关闭") { sheet = nil }
                }
            }
            // 直接注入/恢复备份二次确认（sheet 内单个 alert，
            // 不与根界面 alert 叠加）
            .alert(confirmExportAction == 2
                   ? "恢复备份？" : "直接注入到原存档？",
                   isPresented: Binding(
                       get: { confirmExportAction != nil },
                       set: { if !$0 { confirmExportAction = nil } })) {
                if confirmExportAction == 2 {
                    Button("恢复备份", role: .destructive) {
                        confirmExportAction = nil
                        model.restoreBackup()
                    }
                } else {
                    Button("直接注入", role: .destructive) {
                        confirmExportAction = nil
                        model.injectIntoSource()
                    }
                }
                Button("取消", role: .cancel) {
                    confirmExportAction = nil
                }
            } message: {
                Text(confirmExportAction == 2
                     ? "用 .bak 备份覆盖「\(model.injectTargetName ?? "原存档")」"
                       + "当前内容？备份文件本身会保留。"
                     : "把\(model.exportFormat.exportLabel)新存档写回"
                       + "「\(model.injectTargetName ?? "原存档")」？"
                       + "注入前自动备份原文件为 .bak，校验后原子替换，"
                       + "失败自动回滚。")
            }
        }
        .presentationDetents([.large])
        .presentationDragIndicator(.visible)
        .presentationCornerRadius(24)
    }

    /// 「写到哪里」自研分段行：默认另外导出；直接注入只对应用文件区
    /// 内文件可选，外部文件置灰并说明只能另外导出。
    private func writeModeRow(unselectedBg: Color) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Text("写到哪里")
                    .font(.footnote)
                    .foregroundStyle(secondaryText)
                Text("默认另外导出")
                    .font(.caption)
                    .foregroundStyle(secondaryText)
                Spacer(minLength: 0)
            }
            HStack(spacing: 6) {
                Button {
                    Haptics.selection()
                    model.writeMode = .exportCopy
                } label: {
                    Text("另外导出")
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(1)
                        .frame(maxWidth: .infinity, minHeight: 44)
                }
                .buttonStyle(ProButtonStyle(
                    background: model.writeMode == .exportCopy
                        ? primaryBg : unselectedBg,
                    foreground: model.writeMode == .exportCopy
                        ? .white : .primary,
                    border: borderColor, horizontalPadding: 6))
                Button {
                    Haptics.selection()
                    model.writeMode = .inject
                } label: {
                    Text("直接注入")
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(1)
                        .frame(maxWidth: .infinity, minHeight: 44)
                }
                .buttonStyle(ProButtonStyle(
                    background: model.writeMode == .inject
                        ? primaryBg : unselectedBg,
                    foreground: model.writeMode == .inject
                        ? .white : .primary,
                    border: borderColor, horizontalPadding: 6))
                .disabled(!model.canInject)
                .opacity(model.canInject ? 1 : 0.45)
            }
            .padding(4)
            .background(fieldBg, in: Capsule())
            .overlay(Capsule().stroke(borderColor, lineWidth: 1))
            Text(model.canInject
                 ? "直接注入写回「\(model.injectTargetName ?? "原存档")」，"
                   + "注入前自动备份原文件为 .bak，临时校验后原子替换，"
                   + "失败自动回滚；注入需二次确认。"
                 : "这个存档是从外部打开的，拿不到原文件位置，只能另外导出；"
                   + "从应用文件区打开的存档才能直接注入。")
                .font(.caption)
                .foregroundStyle(secondaryText)
        }
    }

    private func infoRow(_ key: String, _ value: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text(key).foregroundStyle(secondaryText)
            Spacer()
            Text(value).fontWeight(.medium)
                .multilineTextAlignment(.trailing)
        }
        .font(.subheadline)
    }

    // MARK: 动作（全部走原有模型/选择器逻辑）

    /// 「打开存档」进自研文件浏览器（应用文件区）；外部存档走系统选择器。
    private func openSave() {
        guard model.busyMessage == nil else {
            model.errorMessage = "正在处理中，等它完成再打开存档"
            return
        }
        sheet = .browserOpenSave
    }

    private func openSaveFromFilesApp() {
        guard model.busyMessage == nil else {
            model.errorMessage = "正在处理中，等它完成再打开存档"
            return
        }
        if !PickerPresenter.presentSavePicker(onPick: { url in
            model.pickSave(url: url)
        }) { model.errorMessage = "选择器没打开，稍后再试一次" }
    }

    private func chooseImageFromLibrary() {
        guard model.busyMessage == nil else {
            model.errorMessage = "正在处理中，等它完成再选图片"
            return
        }
        sheet = .browserOpenImage
    }

    private func choosePhoto() {
        guard model.busyMessage == nil else {
            model.errorMessage = "正在处理中，等它完成再选图片"
            return
        }
        if !PickerPresenter.presentPhotoPicker(
            onData: { data in model.loadImage(data: data, name: nil) },
            onError: { model.photoLoadFailed() },
            onStarted: { model.photoLoadStarted() }) {
            model.errorMessage = "选择器没打开，稍后再试一次"
        }
    }

    private func chooseImageFile() {
        guard model.busyMessage == nil else {
            model.errorMessage = "正在处理中，等它完成再选图片"
            return
        }
        if !PickerPresenter.presentImageFilePicker(onPick: { url in
            model.loadImageFile(url: url)
        }) { model.errorMessage = "选择器没打开，稍后再试一次" }
    }

    /// 「保存副本」进自研浏览器保存模式（存到应用文件区指定名）；
    /// 导出格式改过先重新打包（prepareOutput），完成页内失败
    /// 显示在 exportError，不弹根 alert。从完成弹窗里点时先关弹窗
    /// 再换 sheet，避免 sheet 叠 sheet。
    private func saveCopy() {
        model.prepareOutput { [self] ok in
            guard ok else {
                if sheet == nil {
                    model.errorMessage = model.exportError
                        ?? "导出文件不在了，重新导入一次再保存"
                }
                return
            }
            if sheet == nil {
                sheet = .browserSave
            } else {
                sheet = nil
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) {
                    sheet = .browserSave
                }
            }
        }
    }

    /// 保存到文件 App（系统导出，保留原有路径；格式改过先重新打包）。
    private func saveCopyToFilesApp() {
        model.prepareOutput { [self] ok in
            guard ok, let out = model.outputURL else {
                if sheet == nil {
                    model.errorMessage = model.exportError
                        ?? "导出文件不在了，重新导入一次再保存"
                }
                return
            }
            presentAfterSheetDismissed {
                if !PickerPresenter.presentExport(url: out, onSaved: {
                    model.exportSaved = true
                }) {
                    model.errorMessage = "保存界面没打开，稍后再试一次"
                }
            }
        }
    }

    private func shareOutput() {
        model.prepareOutput { [self] ok in
            guard ok, let out = model.outputURL else {
                if sheet == nil {
                    model.errorMessage = model.exportError
                        ?? "导出文件不在了，重新导入一次再分享"
                }
                return
            }
            presentAfterSheetDismissed {
                if !PickerPresenter.presentShare(url: out, onShared: {
                    model.shared = true
                }) {
                    model.errorMessage = "分享界面没打开，稍后再试一次"
                }
            }
        }
    }

    /// 从完成弹窗里保存/分享时先关弹窗，等消失动画结束再弹 UIKit 选择器，
    /// 否则根界面已有 presented 的 sheet，选择器会被挡住弹不出来。
    private func presentAfterSheetDismissed(_ action: @escaping () -> Void) {
        if sheet == nil {
            action()
        } else {
            sheet = nil
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) { action() }
        }
    }

    // MARK: 文案小工具

    private func quantLabel(_ bits: Int) -> String {
        switch bits {
        case 8: return "原图 · 8bit"
        case 4: return "省体积 · 4bit"
        default: return "均衡 · 5bit"
        }
    }

    private func adaptLabel(_ mode: AdaptMode) -> String {
        switch mode {
        case .crop: return "裁剪填满"
        case .fit: return "留边"
        case .stretch: return "拉伸"
        }
    }

    private func borderLabel(_ choice: Int) -> String {
        switch choice {
        case 1: return "黑"
        case 2: return "白"
        default: return "平均色"
        }
    }

    private func backingLabel(_ backing: MapArtEngine.Backing) -> String {
        switch backing {
        case .smoothStone: return "平滑石头"
        case .quartz: return "石英块"
        case .none: return "无"
        }
    }

    /// 地图画编号范围（行-列，照安卓）：1×1 只写 1-1。
    private func numberingRange(w: Int, h: Int) -> String {
        (w <= 1 && h <= 1) ? "1-1" : "1-1…\(h)-\(w)"
    }

    /// 从右拆 label：最后 specCount 段是规格，前面拼回文件名
    /// （文件名带「 · 」也不切错）。
    private func splitLabel(_ label: String,
                            specCount: Int) -> (name: String, spec: String) {
        let parts = label.components(separatedBy: " · ")
        guard parts.count > specCount else { return (label, "") }
        return (parts.dropLast(specCount).joined(separator: " · "),
                parts.suffix(specCount).joined(separator: " · "))
    }
}

