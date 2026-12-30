import SwiftUI
import UniformTypeIdentifiers

// MARK: - 根界面（从零重写）
//
// 布局：iPhone（<700）模块化原生单栏——原生 TabView 四页
// （项目/画布/属性/设置）+ NavigationStack + List/Form 模块流，
// 见 PhoneModules.swift，不保留电脑样；iPad ≥1024 原生
// NavigationSplitView 三栏，700–1023 右内嵌左抽屉。
// iPad 多栏无窗口外壳：页眉标题左对齐，无红黄绿三键/圆角外框。
// 清空项目走文件菜单，面板显隐/专注画布走视图菜单，功能不丢。
// 首屏极简：首帧只出静态界面，橙线延迟淡入（TimelineView 不抢首帧、
// 无复杂 Canvas 首帧），引导延迟呈现防呈现竞态闪退。
// 单一 alert + 单一 sheet；UIKit 选择器走 PickerPresenter 从顶层呈现。

struct ContentView: View {
    @StateObject private var store = MapArtStore()
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// 手机 tab 上提到根部：跨档位切回手机不丢当前页。
    @State private var phoneTab: PhoneTab = .project

    // 面板/布局状态
    @State private var showLeft = true
    @State private var showRight = true
    @State private var focusCanvas = false
    @State private var overlayLeft = false
    @State private var overlayRight = false
    @State private var splitVisibility: NavigationSplitViewVisibility = .all
    /// 程序化同步 splitVisibility 的目标值：onChange 见到它就跳过，
    /// 免得「左开右关→.all」被 onChange 反手把右面板又打开。
    @State private var programmaticSplit: NavigationSplitViewVisibility?
    // 选中地图块（1 起，行/列）
    @State private var selectedCol = 1
    @State private var selectedRow = 1
    // 画布缩放（捏合真缩放，状态栏显示百分比）
    @State private var zoom: CGFloat = 1
    @State private var baseZoom: CGFloat = 1
    // 深浅色：0 跟随系统 1 浅色 2 深色，持久化冷启动保留
    @AppStorage("schemeChoice") private var schemeChoice = 0
    // 主题：只监听不直接读值——设置里一改，根部重绘、子视图以新
    // Ink / Palette 值重求值，全 App 即时换色（不拆视图树保状态）
    @AppStorage(Palette.themeIdKey) private var themeId = "orange"
    @AppStorage(Palette.customHexKey)
    private var customHex = Palette.defaultCustomHex
    // 开屏引导首次只自动看一遍，之后只能从设置重看
    @AppStorage("orangeOnboardingSeen") private var onboardingSeen = false
    // 调试开关（长按版本号露出）：再闪退可当场关开屏橙线/关引导定位
    @AppStorage("debugDisableLines") private var debugDisableLines = false
    @AppStorage("debugDisableOnboarding") private var debugDisableOnboarding = false
    @State private var presentationToken = 0
    // 文件浏览器「— 收起」保留位置：记住上次目录，重开回到原处；
    // 持久化，进程被杀重开也还在（失效路径浏览器自己会回默认目录）
    // 文件浏览器分模式记目录（打开存档/选择图片/保存副本三键）。
    @AppStorage("browserLastDirSave") private var browserDirSave = ""
    @AppStorage("browserLastDirImage") private var browserDirImage = ""
    @AppStorage("browserLastDirExport") private var browserDirExport = ""
    private func browserLastDir(_ storage: Binding<String>) -> Binding<String?> {
        Binding(get: { storage.wrappedValue.isEmpty ? nil : storage.wrappedValue },
                set: { storage.wrappedValue = $0 ?? "" })
    }
    // 弹窗：单一 sheet + 单一 alert
    @State private var sheet: InfoSheet?
    @State private var confirmingClear = false
    @State private var lastTier: PanelLayout?
    @State private var dropHighlighted = false

    private var ink: Ink {
        Ink(scheme: colorScheme, themeId: themeId, customHex: customHex)
    }

    private var actions: ScreenActions {
        ScreenActions(openSave: openSave,
                      chooseImageFromLibrary: chooseImageFromLibrary,
                      choosePhoto: choosePhoto,
                      chooseImageFile: chooseImageFile,
                      addBatchPhotos: {
                          _ = store.presentBatchPhotoPicker()
                      },
                      addBatchFiles: {
                          _ = store.presentBatchImageFilePicker()
                      },
                      saveCopy: saveCopy,
                      saveCopyToFilesApp: saveCopyToFilesApp,
                      shareOutput: shareOutput,
                      showDone: { sheet = .done },
                      openSaveFromFilesApp: openSaveFromFilesApp,
                      requestClear: {
                          if store.busyMessage == nil {
                              confirmingClear = true
                          } else {
                              store.errorMessage = "正在处理中，等它完成再清空项目"
                          }
                      })
    }

    // MARK: 主体

    var body: some View {
        GeometryReader { geo in
            // 档位 ±24pt 迟滞：拖宽在断点附近不反复跳档丢状态。
            // iPhone 横屏宽过 700 也不进桌面档：compact sizeClass
            // 强制手机单栏；只有 iPad（regular）才多栏，均无窗口外壳。
            let tier = horizontalSizeClass == .compact
                ? PanelLayout.compact
                : PanelLayout.forWidth(geo.size.width,
                                       previous: lastTier)
            // 矮窗口（Stage Manager / 分屏横置）：状态栏先让位给画布，
            // 信息在工具栏预计增量和右面板里都有，不丢功能
            let compactHeight = geo.size.height < 560
            ZStack {
                // 内容页停常驻橙线（动态线只保留开屏引导），
                // 静止页无持续重绘、玻璃栏不采样游线。
                ink.window.ignoresSafeArea()
                if tier == .compact {
                    // iPhone：模块化原生单栏，标题/菜单/工具/状态栏
                    // 桌面件一律不出现，菜单收进各页「更多」
                    PhoneRootView(store: store, ink: ink, actions: actions,
                                  selectedCol: $selectedCol,
                                  selectedRow: $selectedRow,
                                  zoom: $zoom, baseZoom: $baseZoom,
                                  sheet: $sheet,
                                  schemeChoice: $schemeChoice,
                                  debugDisableLines: $debugDisableLines,
                                  debugDisableOnboarding:
                                      $debugDisableOnboarding,
                                  tab: $phoneTab)
                } else {
                    VStack(spacing: 0) {
                        titleBar(tier: tier)
                        if !focusCanvas {
                            // 矮窗菜单栏并入工具栏「更多」，给画布让高。
                            if !compactHeight { menuBar(tier: tier) }
                            toolBar(tier: tier, compactHeight: compactHeight)
                        }
                        mainArea(tier: tier, size: geo.size)
                        if !compactHeight {
                            statusBar(tier: tier)
                        }
                    }
                    .frame(maxWidth: 1600)
                    .background(ink.panel)
                    .frame(maxWidth: .infinity)
                }
            }
            .onAppear { lastTier = tier }
            .onChange(of: tier) { _, newTier in lastTier = newTier }
            .overlay(alignment: .topTrailing) {
                // iPad 专注画布保留悬浮退出钮：菜单/工具栏藏起后
                // 不用靠手势猜怎么退出。
                if focusCanvas && tier != .compact {
                    Button {
                        Haptics.tap()
                        toggleFocusCanvas()
                    } label: {
                        Label("退出专注",
                              systemImage:
                                "arrow.down.right.and.arrow.up.left")
                            .font(.system(size: UiSize.small)
                                .weight(.semibold))
                            .frame(minWidth: 48, minHeight: 48)
                            .padding(.horizontal, 8)
                            .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(ink.text)
                    .background(ink.panel, in: Capsule())
                    .overlay(Capsule().stroke(ink.border, lineWidth: 1))
                    .shadow(color: .black.opacity(0.18), radius: 12, y: 4)
                    .padding(24)
                    .accessibilityLabel("退出专注画布")
                }
            }
            .overlay {
                if dropHighlighted {
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .stroke(ink.accent, lineWidth: 3)
                        .padding(8)
                        .allowsHitTesting(false)
                }
            }
            .onDrop(of: [.fileURL], isTargeted: $dropHighlighted) { providers in
                guard let provider = providers.first else { return false }
                provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier,
                                  options: nil) { item, _ in
                    let url = (item as? URL)
                        ?? (item as? Data).flatMap {
                            URL(dataRepresentation: $0, relativeTo: nil)
                        }
                    guard let url else { return }
                    Task { @MainActor in
                        let ext = url.pathExtension.lowercased()
                        if ["zip", "mcworld"].contains(ext) {
                            store.openExternalSave(url: url)
                        } else {
                            store.loadImageFile(url: url)
                        }
                    }
                }
                return true
            }
            .animation(reduceMotion ? nil
                       : .spring(response: 0.38, dampingFraction: 0.88),
                       value: overlayLeft)
            .animation(reduceMotion ? nil
                       : .spring(response: 0.38, dampingFraction: 0.88),
                       value: overlayRight)
            .animation(reduceMotion ? nil
                       : .spring(response: 0.38, dampingFraction: 0.88),
                       value: focusCanvas)
            .animation(reduceMotion ? nil
                       : .spring(response: 0.38, dampingFraction: 0.88),
                       value: showLeft)
            .animation(reduceMotion ? nil
                       : .spring(response: 0.38, dampingFraction: 0.88),
                       value: showRight)
        }
        .environment(\.themeRevision, themeId + "|" + customHex)
        .tint(ink.accent)
        .preferredColorScheme(Palette.preferredScheme(choice: schemeChoice))
        // 状态栏永远显示，不隐藏。
        .statusBarHidden(false)
        // 外部文件打开：入口 onOpenURL 转发通知，这里关 sheet 再走业务层
        .onReceive(NotificationCenter.default
            .publisher(for: .mapArtOpenURL)) { note in
            guard let url = note.object as? URL else { return }
            // 外部打开先清清空确认，免得 alert 与新存档打架。
            confirmingClear = false
            if store.busyMessage != nil {
                store.errorMessage = "正在处理中，这个存档没读入，等它完成再打开"
                return
            }
            sheet = nil
            store.openExternalSave(url: url)
        }
        .overlay { busyOverlay }
        .overlay(alignment: .bottom) {
            if let notice = store.noticeMessage {
                Text(notice)
                    .font(.system(size: UiSize.small).weight(.medium))
                    .padding(.horizontal, 16)
                    .padding(.vertical, 12)
                    .background(ink.panel, in: Capsule())
                    .overlay(Capsule().stroke(ink.border, lineWidth: 1))
                    .shadow(color: .black.opacity(0.18), radius: 12, y: 4)
                    // toast 避底栏：手机避 TabView 底栏，
                    // 大屏避状态栏，不压在栏上。
                    .padding(.bottom,
                             horizontalSizeClass == .compact ? 96 : 72)
                    .task(id: notice) {
                        try? await Task.sleep(nanoseconds: 3_000_000_000)
                        if store.noticeMessage == notice {
                            store.noticeMessage = nil
                        }
                    }
            }
        }
        .alert(alertTitle, isPresented: alertBinding) {
            if confirmingClear {
                Button("取消", role: .cancel) { confirmingClear = false }
                Button("清空项目", role: .destructive) {
                    confirmingClear = false
                    store.clearProject()
                    selectedCol = 1
                    selectedRow = 1
                    zoom = 1
                    baseZoom = 1
                }
            } else {
                Button("知道了", role: .cancel) { store.errorMessage = nil }
            }
        } message: {
            Text(alertMessage)
        }
        .sheet(item: $sheet) { item in
            sheetContent(item)
                .interactiveDismissDisabled(store.busyMessage != nil)
        }
        .task {
            // 首帧未入窗口层级就呈现 sheet 会触发呈现竞态闪退，等界面站稳再弹
            if !onboardingSeen && !debugDisableOnboarding && sheet == nil {
                try? await Task.sleep(nanoseconds: 600_000_000)
                if !onboardingSeen && !debugDisableOnboarding && sheet == nil {
                    sheet = .onboarding
                }
            }
        }
        .onChange(of: store.step) { _, newStep in
            // 导入成功（业务层把 step 置 2）就弹完成信息。
            if newStep == 2 {
                Haptics.success()
                sheet = .done
            }
        }
        .onChange(of: splitVisibility) { _, newValue in
            if newValue == programmaticSplit {
                programmaticSplit = nil
                return
            }
            // 系统侧栏手势/按钮改了显隐，同步回 showLeft/showRight，
            // 菜单文案与面板状态不脱节。
            switch newValue {
            case .detailOnly:
                showLeft = false
                showRight = false
            case .doubleColumn:
                showLeft = false
                showRight = true
            case .all:
                showLeft = true
                showRight = true
            default:
                break
            }
        }
        .onChange(of: store.errorMessage) { _, newValue in
            if newValue != nil { Haptics.error() }
        }
        .onChange(of: store.imageLabel) { _, _ in
            zoom = 1
            baseZoom = 1
        }
        // 预览重算只由 store 内部 didSet 触发（唯一真源），
        // 这里只做选中块钳制，不重复重算。
        .onChange(of: store.gridW) { _, newValue in
            selectedCol = min(selectedCol, max(1, newValue))
        }
        .onChange(of: store.gridH) { _, newValue in
            selectedRow = min(selectedRow, max(1, newValue))
        }
    }

    // MARK: 根 alert / 忙碌遮罩

    private var alertTitle: String {
        confirmingClear ? "清空当前项目？" : "出问题了"
    }
    private var alertMessage: String {
        confirmingClear
            ? "已选的存档、图片、导入结果和拼图设置都会清掉，回到初始状态。原存档文件不会被动。"
            : (store.errorMessage ?? "")
    }
    private var alertBinding: Binding<Bool> {
        Binding(get: { confirmingClear || store.errorMessage != nil },
                set: { if !$0 { confirmingClear = false; store.errorMessage = nil } })
    }

    @ViewBuilder
    private var busyOverlay: some View {
        if let message = store.busyMessage {
            ZStack {
                Color.black.opacity(0.35).ignoresSafeArea()
                // 大字号/矮窗口时卡片可滚动，不溢出屏幕
                ScrollView { busyCard(message: message) }
                    .accessibilityAddTraits(.isModal)
                    .padding(32)
            }
        }
    }

    private func busyCard(message: String) -> some View {
        VStack(spacing: 16) {
            Text("处理中").font(.system(size: UiSize.body).weight(.semibold))
            HStack(spacing: 16) {
                ProgressView()
                Text(message)
                    .font(.system(size: UiSize.body))
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
            }
            // 不可取消的操作不显示取消钮，免得点了没反应
            if store.busyCancellable {
                Button("取消", role: .cancel) { store.cancelBusy() }
                    .buttonStyle(ProButtonStyle(background: ink.toolbarBg,
                                                foreground: .primary,
                                                border: ink.border))
            }
        }
        .padding(24)
        .frame(maxWidth: 420)
        .background(ink.panel,
                    in: RoundedRectangle(cornerRadius: 24, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 24, style: .continuous)
            .stroke(ink.border, lineWidth: 1))
        .shadow(color: .black.opacity(0.22), radius: 24, y: 8)
    }

    // MARK: 标题栏

    private var displayTitle: String {
        if store.sourceImage != nil || store.saveLabel != nil {
            return "地图画导入 · \(store.effectiveArtName)"
        }
        return "地图画导入"
    }

    private func titleBar(tier: PanelLayout) -> some View {
        // 普通页眉：标题左对齐，无窗口三键/居中窗口栏。
        HStack(spacing: 8) {
            Text(displayTitle)
                .font(.system(size: UiSize.title, design: .serif)
                    .weight(.semibold))
                .lineLimit(1)
                .minimumScaleFactor(0.75)
                .truncationMode(.middle)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, UiSize.page)
        .frame(minHeight: UiSize.button)
        .barSurface(border: ink.border, edge: .bottom)
    }

    private func toggleFocusCanvas() {
        focusCanvas.toggle()
        overlayLeft = false
        overlayRight = false
        if !focusCanvas {
            showLeft = true
            showRight = true
            syncSplitVisibility()
        }
    }

    /// showLeft/showRight → splitVisibility 单向同步
    /// （三栏无「只藏 detail」档：左开右关走 .all + 空 detail，
    /// 其余档位一一对应）。
    private func syncSplitVisibility() {
        let target: NavigationSplitViewVisibility
        if !showLeft && !showRight {
            target = .detailOnly
        } else if !showLeft {
            target = .doubleColumn
        } else {
            target = .all
        }
        if splitVisibility != target {
            programmaticSplit = target
            splitVisibility = target
        }
    }

    // MARK: 菜单栏七组（每项都是真功能，窄屏横滑不截断）

    private func menuBar(tier: PanelLayout) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                fileMenu
                editMenu
                importMenu
                exportMenu
                viewMenu(tier: tier)
                toolsMenu
                helpMenu
            }
            .padding(.horizontal, UiSize.page)
            .padding(.vertical, 4)
        }
        .barSurface(border: ink.border, edge: .bottom)
    }

    private var fileMenu: some View {
        Menu {
            Button { openSave() } label: {
                Label("打开存档…", systemImage: "archivebox")
            }
            .keyboardShortcut("o", modifiers: .command)
            Button { openSaveFromFilesApp() } label: {
                Label("从文件 App 打开存档…", systemImage: "folder")
            }
            Menu("选择图片") { ImageSourceMenuItems(actions: actions) }
            Divider()
            Button(role: .destructive) { confirmingClear = true } label: {
                Label("清空项目…", systemImage: "trash")
            }
            .disabled(store.busyMessage != nil)
        } label: { CapsuleMenuLabel(ink: ink, title: "文件") }
    }

    @ViewBuilder
    private var fileMenuContent: some View {
        Button { openSave() } label: {
            Label("打开存档…", systemImage: "archivebox")
        }
        Button { sheet = .help } label: {
            Label("使用说明", systemImage: "questionmark.circle")
        }
        Button { sheet = .settings } label: {
            Label("设置", systemImage: "gearshape")
        }
        Button(role: .destructive) { confirmingClear = true } label: {
            Label("清空项目…", systemImage: "trash")
        }
        .disabled(store.busyMessage != nil)
    }

    private var editMenu: some View {
        Menu {
            Button { store.rotateImage() } label: {
                Label("旋转 90°", systemImage: "rotate.right")
            }
            .keyboardShortcut("r", modifiers: .command)
            .disabled(store.sourceImage == nil || store.rotating
                      || store.busyMessage != nil)
            Button { store.copyTemplateName() } label: {
                Label(store.result == nil ? "复制模板名（输入的）" : "复制模板名",
                      systemImage: "doc.on.doc")
            }
            Divider()
            Button { store.resetSettings() } label: {
                Label("重置拼图设置（含命名与预置）",
                      systemImage: "arrow.counterclockwise")
            }
            .disabled(store.busyMessage != nil)
        } label: { CapsuleMenuLabel(ink: ink, title: "编辑") }
    }

    private var importMenu: some View {
        Menu {
            Button { store.doImport() } label: {
                Label("导入生成", systemImage: "square.grid.3x3.fill")
            }
            .keyboardShortcut(.return, modifiers: .command)
            .disabled(!store.canImport)
            Button { store.doBatchImport() } label: {
                Label("批量导入生成（\(store.batchQueue.count) 张）",
                      systemImage: "photo.on.rectangle.angled")
            }
            .disabled(!store.canBatchImport)
            if store.hasBatchPendingPack {
                Button { store.repackBatch() } label: {
                    Label("重新打包（批量）", systemImage: "shippingbox")
                }
                .disabled(store.busyMessage != nil)
            }
            Button { sheet = .done } label: {
                Label("查看导入结果", systemImage: "checkmark.circle")
            }
            .disabled(store.result == nil)
            Divider()
            Button { sheet = .estimate } label: {
                Label("预计增量说明", systemImage: "chart.bar")
            }
        } label: { CapsuleMenuLabel(ink: ink, title: "导入") }
    }

    private var exportMenu: some View {
        Menu {
            Button { saveCopy() } label: {
                Label("保存副本到应用文件区…",
                      systemImage: "square.and.arrow.down")
            }
            .keyboardShortcut("s", modifiers: .command)
            .disabled(store.result == nil || store.busyMessage != nil)
            Button { saveCopyToFilesApp() } label: {
                Label("保存到文件 App…", systemImage: "folder")
            }
            .disabled(store.result == nil || store.busyMessage != nil)
            Button { shareOutput() } label: {
                Label("分享新存档", systemImage: "square.and.arrow.up")
            }
            .disabled(store.result == nil || store.busyMessage != nil)
            Divider()
            Button { store.copyTemplateName() } label: {
                Label(store.result == nil ? "复制模板名（输入的）" : "复制模板名",
                      systemImage: "doc.on.doc")
            }
            if store.canInject && store.backupAvailable {
                Button { sheet = .done } label: {
                    Label("恢复备份…", systemImage: "arrow.counterclockwise")
                }
            }
        } label: { CapsuleMenuLabel(ink: ink, title: "导出") }
    }

    private func viewMenu(tier: PanelLayout) -> some View {
        Menu {
            Button(leftPanelVisible(tier: tier) ? "隐藏左面板" : "显示左面板") {
                toggleLeftPanel(tier: tier)
            }
            Button(rightPanelVisible(tier: tier) ? "隐藏右面板" : "显示右面板") {
                toggleRightPanel(tier: tier)
            }
            Button(focusCanvas ? "退出专注画布" : "专注画布") {
                toggleFocusCanvas()
            }
            Divider()
            schemeButton("跟随系统", choice: 0)
            schemeButton("浅色", choice: 1)
            schemeButton("深色", choice: 2)
            Divider()
            Button("放大画布") { setZoom(zoom * 1.25) }
            Button("缩小画布") { setZoom(zoom / 1.25) }
            Button("缩放 100%") { setZoom(1) }
        } label: { CapsuleMenuLabel(ink: ink, title: "视图") }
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
            Button { store.applyRecommendedGrid() } label: {
                Label("按图片比例推荐尺寸", systemImage: "aspectratio")
            }
            .disabled(store.sourceImage == nil || store.busyMessage != nil)
            Menu("留边边色") {
                borderButton("平均色", choice: 0)
                borderButton("黑", choice: 1)
                borderButton("白", choice: 2)
            }
            .disabled(store.adapt != .fit)
            Divider()
            Button("清空已选存档与图片") { store.clearSelectedFiles() }
                .disabled((store.saveLabel == nil && store.sourceImage == nil)
                          || store.busyMessage != nil)
            Button { store.refreshPreview() } label: {
                Label("重新计算预览", systemImage: "arrow.clockwise")
            }
            .disabled(store.sourceImage == nil)
            Divider()
            Button { sheet = .dedup } label: {
                Label("去重说明", systemImage: "square.on.square")
            }
        } label: { CapsuleMenuLabel(ink: ink, title: "工具") }
    }

    @ViewBuilder
    private func borderButton(_ title: String, choice: Int) -> some View {
        Button {
            Haptics.selection()
            store.borderChoice = choice
        } label: {
            if store.borderChoice == choice {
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
        } label: { CapsuleMenuLabel(ink: ink, title: "帮助") }
    }

    // MARK: 工具栏（导入生成/右面板钮固定在滚动区外，窄屏不用横滑找）

    private func toolBar(tier: PanelLayout,
                         compactHeight: Bool = false) -> some View {
        let isCompact = tier == .compact
        let btnPad: CGFloat = isCompact ? 12 : 16
        let iconPad: CGFloat = isCompact ? 10 : 14
        return HStack(spacing: isCompact ? 6 : 10) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: isCompact ? 6 : 8) {
                    Button { toggleLeftPanel(tier: tier) } label: {
                        Image(systemName: "sidebar.left")
                    }
                    .buttonStyle(ProButtonStyle(background: ink.toolbarBg,
                                                foreground: .primary,
                                                border: ink.border,
                                                horizontalPadding: iconPad))
                    .accessibilityLabel("左面板（项目）")
                    Button { openSave() } label: {
                        Label("打开存档", systemImage: "archivebox")
                    }
                    .buttonStyle(ProButtonStyle(background: ink.primary,
                                                foreground: .white,
                                                border: .clear,
                                                horizontalPadding: btnPad))
                    Menu {
                        ImageSourceMenuItems(actions: actions)
                    } label: {
                        CapsuleMenuLabel(ink: ink, title: "选择图片",
                                         symbol: "photo",
                                         horizontalPadding: btnPad)
                    }
                    Button { store.rotateImage() } label: {
                        Label(store.rotating ? "旋转中…" : "旋转 90°",
                              systemImage: "rotate.right")
                    }
                    .buttonStyle(ProButtonStyle(background: ink.toolbarBg,
                                                foreground: .primary,
                                                border: ink.border,
                                                horizontalPadding: btnPad))
                    .disabled(store.sourceImage == nil || store.rotating
                              || store.busyMessage != nil)
                    Button { saveCopy() } label: {
                        Label("保存副本", systemImage: "square.and.arrow.down")
                    }
                    .buttonStyle(ProButtonStyle(background: ink.toolbarBg,
                                                foreground: .primary,
                                                border: ink.border,
                                                horizontalPadding: btnPad))
                    .disabled(store.result == nil || store.busyMessage != nil)
                    Button { shareOutput() } label: {
                        Label("分享", systemImage: "square.and.arrow.up")
                    }
                    .buttonStyle(ProButtonStyle(background: ink.toolbarBg,
                                                foreground: .primary,
                                                border: ink.border,
                                                horizontalPadding: btnPad))
                    .disabled(store.result == nil || store.busyMessage != nil)
                }
                .padding(.vertical, 2)
                .padding(.horizontal, 2)
            }
            Button { store.doImport() } label: {
                Label(isCompact ? "导入" : "导入生成",
                      systemImage: "square.grid.3x3.fill")
            }
            .buttonStyle(ProButtonStyle(background: ink.primary,
                                        foreground: .white,
                                        border: .clear,
                                        horizontalPadding: btnPad))
            .disabled(!store.canImport)
            .accessibilityLabel("导入生成")
            if compactHeight {
                Menu {
                    fileMenuContent
                } label: {
                    CapsuleMenuLabel(ink: ink, title: "更多",
                                     horizontalPadding: btnPad)
                }
            }
            Button { toggleRightPanel(tier: tier) } label: {
                Image(systemName: "sidebar.right")
            }
            .buttonStyle(ProButtonStyle(background: ink.toolbarBg,
                                        foreground: .primary,
                                        border: ink.border,
                                        horizontalPadding: iconPad))
            .accessibilityLabel("右面板（属性）")
            if tier != .compact {
                VStack(alignment: .trailing, spacing: 0) {
                    Text("预计增量")
                        .font(.system(size: UiSize.small))
                        .foregroundStyle(ink.secondary)
                    Text(store.estimate == -1 ? "—"
                         : fmtSignedBytes(store.estimate))
                        .font(.system(size: UiSize.title).weight(.semibold))
                        .foregroundStyle(ink.accent)
                        .lineLimit(1)
                }
                .fixedSize()
                .accessibilityElement(children: .combine)
                .accessibilityLabel(store.estimate < 0
                                    ? "预计增量未计算"
                                    : "预计增量 \(fmtSignedBytes(store.estimate))")
            }
        }
        .padding(.horizontal, UiSize.page)
        .padding(.vertical, 6)
        .barSurface(border: ink.border, edge: .bottom)
    }

    // MARK: 主区域三档组装（内嵌面板 / 抽屉+遮罩），画布优先

    private func leftPanelVisible(tier: PanelLayout) -> Bool {
        if !tier.leftInline { return overlayLeft }
        return showLeft && !focusCanvas
            && splitVisibility != .detailOnly
            && splitVisibility != .doubleColumn
    }
    private func rightPanelVisible(tier: PanelLayout) -> Bool {
        if !tier.rightInline { return overlayRight }
        return showRight && !focusCanvas
            && splitVisibility != .detailOnly
    }
    private func toggleLeftPanel(tier: PanelLayout) {
        Haptics.tap()
        if tier.leftInline {
            focusCanvas = false
            showLeft.toggle()
            syncSplitVisibility()
        } else {
            overlayLeft.toggle()
            if overlayLeft { overlayRight = false }
        }
    }
    private func toggleRightPanel(tier: PanelLayout) {
        Haptics.tap()
        if tier.rightInline {
            focusCanvas = false
            showRight.toggle()
            syncSplitVisibility()
        } else {
            overlayRight.toggle()
            if overlayRight { overlayLeft = false }
        }
    }

    private func mainArea(tier: PanelLayout, size: CGSize) -> some View {
        // 面板宽度随窗口走但有上下限：大 iPad 面板不无限宽，画布吃余量；
        // 刚够内嵌时面板收窄，画布不被挤没
        let leftWidth = min(284, max(240, size.width * 0.24))
        let rightWidth = min(324, max(280, size.width * 0.27))
        let showOverlayLeft = !tier.leftInline && !focusCanvas && overlayLeft
        let showOverlayRight = !tier.rightInline && !focusCanvas && overlayRight
        return ZStack {
            if tier == .regular && !focusCanvas {
                // iPad 三栏走原生 NavigationSplitView，列宽有界
                NavigationSplitView(columnVisibility: $splitVisibility) {
                    if showLeft {
                        projectPanel
                            .navigationSplitViewColumnWidth(
                                min: 240, ideal: leftWidth, max: 320)
                    }
                } content: {
                    canvasPanel
                } detail: {
                    if showRight {
                        propertyPanel
                            .navigationSplitViewColumnWidth(
                                min: 280, ideal: rightWidth, max: 380)
                    }
                }
                .navigationSplitViewStyle(.balanced)
            } else {
                HStack(spacing: UiSize.spacing) {
                    if tier.leftInline && showLeft && !focusCanvas {
                        projectPanel
                            .frame(width: leftWidth)
                            .frame(maxHeight: .infinity)
                            .cardStyle(border: ink.border)
                    }
                    canvasPanel
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .cardStyle(border: ink.border)
                    if tier.rightInline && showRight && !focusCanvas {
                        propertyPanel
                            .frame(width: rightWidth)
                            .frame(maxHeight: .infinity)
                            .cardStyle(border: ink.border)
                    }
                }
                .padding(UiSize.page)
            }
            if showOverlayLeft || showOverlayRight {
                // 遮罩只盖主区域，不蔓延到标题/工具/状态栏；点按关双抽屉
                Color.black.opacity(0.28)
                    .onTapGesture {
                        overlayLeft = false
                        overlayRight = false
                    }
                if showOverlayLeft {
                    HStack(spacing: 0) {
                        projectPanel
                            .frame(width: min(320, size.width * 0.88))
                            .frame(maxHeight: .infinity)
                            .cardStyle(border: ink.border)
                            .shadow(color: .black.opacity(0.30),
                                    radius: 22, x: 8)
                            .padding(8)
                        Spacer(minLength: 0)
                    }
                    .accessibilityAddTraits(.isModal)
                }
                if showOverlayRight {
                    HStack(spacing: 0) {
                        Spacer(minLength: 0)
                        propertyPanel
                            .frame(width: min(340, size.width * 0.90))
                            .frame(maxHeight: .infinity)
                            .cardStyle(border: ink.border)
                            .shadow(color: .black.opacity(0.30),
                                    radius: 22, x: -8)
                            .padding(8)
                    }
                    .accessibilityAddTraits(.isModal)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var projectPanel: some View {
        ProjectPanel(store: store, ink: ink, actions: actions,
                     selectedCol: $selectedCol, selectedRow: $selectedRow)
    }

    private var propertyPanel: some View {
        PropertyPanel(store: store, ink: ink, actions: actions)
    }

    private var canvasPanel: some View {
        CanvasPanel(store: store, ink: ink, actions: actions,
                    selectedCol: $selectedCol, selectedRow: $selectedRow,
                    zoom: $zoom, baseZoom: $baseZoom)
    }

    // MARK: 底部状态栏

    private func statusBar(tier: PanelLayout) -> some View {
        HStack(spacing: 8) {
            Text(statusText)
                .font(.system(size: UiSize.small))
                .lineLimit(1)
                .truncationMode(.tail)
            Spacer(minLength: 8)
            Text("缩放 \(Int((zoom * 100).rounded()))%")
                .font(.system(size: UiSize.small))
                .foregroundStyle(ink.secondary)
                .fixedSize()
            Text("行 \(selectedRow) 列 \(selectedCol)")
                .font(.system(size: UiSize.small))
                .foregroundStyle(ink.secondary)
                .fixedSize()
            if tier != .compact {
                Text("v\(MapArtStore.appVersion)")
                    .font(.system(size: UiSize.small))
                    .foregroundStyle(ink.secondary)
                    .fixedSize()
            }
        }
        .padding(.horizontal, UiSize.page)
        .frame(minHeight: UiSize.button)
        .barSurface(border: ink.border, edge: .top)
    }

    private var statusText: String {
        if let message = store.busyMessage {
            return "忙碌 · \(message)"
        }
        var parts: [String] = []
        if let hint = store.importHint { parts.append(hint) }
        if store.saveLabel != nil { parts.append("存档已载入") }
        parts.append("\(store.gridW * store.gridH) 块地图")
        if let result = store.result {
            parts.append("去重后新增 \(result.newMapCount) 块 · 复用 \(result.reusedMapCount) 块")
        } else if store.estimate >= 0 {
            parts.append("预计 \(fmtSignedBytes(store.estimate))")
        }
        return parts.joined(separator: " · ")
    }

    // MARK: sheet 路由

    @ViewBuilder
    private func sheetContent(_ item: InfoSheet) -> some View {
        switch item {
        case .done:
            DoneSheet(store: store, ink: ink, actions: actions,
                      sheet: $sheet)
        case .help:
            TextSheet(ink: ink, title: "使用说明",
                      text: InfoTexts.help, sheet: $sheet)
        case .about:
            TextSheet(ink: ink, title: "关于地图画导入",
                      text: InfoTexts.about, sheet: $sheet)
        case .estimate:
            TextSheet(ink: ink, title: "预计增量说明",
                      text: InfoTexts.estimate(store: store), sheet: $sheet)
        case .dedup:
            TextSheet(ink: ink, title: "去重说明",
                      text: InfoTexts.dedup(store: store), sheet: $sheet)
        case .onboarding:
            OnboardingSheet(ink: ink, onboardingSeen: $onboardingSeen,
                            sheet: $sheet)
        case .history:
            HistorySheet(store: store, ink: ink, sheet: $sheet)
        case .settings:
            SettingsSheet(store: store, ink: ink,
                          schemeChoice: $schemeChoice,
                          debugDisableLines: $debugDisableLines,
                          debugDisableOnboarding: $debugDisableOnboarding,
                          sheet: $sheet)
        case .browserOpenSave:
            FileBrowserView(mode: .openSave,
                            lastDir: browserLastDir($browserDirSave),
                            onOpen: { url in
                                sheet = nil
                                store.openLibrarySave(url: url)
                            },
                            protectedPaths: store.protectedFilePaths,
                            onClose: { sheet = nil })
        case .browserOpenImage:
            FileBrowserView(mode: .openImage,
                            lastDir: browserLastDir($browserDirImage),
                            onOpen: { url in
                                sheet = nil
                                store.openLibraryImage(url: url)
                            },
                            protectedPaths: store.protectedFilePaths,
                            onClose: { sheet = nil })
        case .browserSave:
            FileBrowserView(mode: .saveCopy,
                            lastDir: browserLastDir($browserDirExport),
                            saveSource: store.outputURL,
                            onSaved: { dest in
                                store.exportSaved = true
                                store.exportMessage = "已保存副本到「\(dest.lastPathComponent)」（\(dest.deletingLastPathComponent().lastPathComponent)）"
                                sheet = .done
                            },
                            protectedPaths: store.protectedFilePaths,
                            onSaveToFilesApp: { saveCopyToFilesApp() },
                            onShare: { shareOutput() },
                            onClose: { sheet = nil })
        }
    }

    // MARK: 动作（呈现逻辑收口，业务走 store / PickerPresenter）

    private func setZoom(_ value: CGFloat) {
        withAnimation(.spring(response: 0.35, dampingFraction: 0.88)) {
            zoom = min(4, max(0.25, value))
        }
        baseZoom = zoom
    }

    /// 「打开存档」进自研文件浏览器（应用文件区）；外部存档走系统选择器。
    private func openSave() {
        guard store.busyMessage == nil else {
            store.errorMessage = "正在处理中，等它完成再打开存档"
            return
        }
        sheet = .browserOpenSave
    }

    private func openSaveFromFilesApp() {
        guard store.busyMessage == nil else {
            store.errorMessage = "正在处理中，等它完成再打开存档"
            return
        }
        if !PickerPresenter.presentSavePicker(onPick: { url in
            store.pickSave(url: url)
        }) { store.errorMessage = "选择器没打开，稍后再试一次" }
    }

    private func chooseImageFromLibrary() {
        guard store.busyMessage == nil else {
            store.errorMessage = "正在处理中，等它完成再选图片"
            return
        }
        sheet = .browserOpenImage
    }

    private func choosePhoto() {
        guard store.busyMessage == nil else {
            store.errorMessage = "正在处理中，等它完成再选图片"
            return
        }
        if !PickerPresenter.presentPhotoPicker(
            onData: { data in store.loadImage(data: data, name: nil) },
            onError: { store.photoLoadFailed() },
            onStarted: { store.photoLoadStarted() }) {
            store.errorMessage = "选择器没打开，稍后再试一次"
        }
    }

    private func chooseImageFile() {
        guard store.busyMessage == nil else {
            store.errorMessage = "正在处理中，等它完成再选图片"
            return
        }
        if !PickerPresenter.presentImageFilePicker(onPick: { url in
            store.loadImageFile(url: url)
        }) { store.errorMessage = "选择器没打开，稍后再试一次" }
    }

    /// 「保存副本」进自研浏览器保存模式（存到应用文件区指定名）；
    /// 导出格式改过先重新打包（prepareOutput），完成页内失败显示在
    /// exportError，不弹根 alert。从完成弹窗里点时先关弹窗再换 sheet，
    /// 避免 sheet 叠 sheet。
    private func saveCopy() {
        store.prepareOutput { [self] ok in
            guard ok else {
                if sheet == nil {
                    store.errorMessage = store.exportError
                        ?? "导出文件不在了，重新导入一次再保存"
                }
                return
            }
            if sheet == nil {
                sheet = .browserSave
            } else {
                sheet = nil
                presentationToken += 1
                let token = presentationToken
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) {
                    if token == presentationToken { sheet = .browserSave }
                }
            }
        }
    }

    /// 保存到文件 App（系统导出；格式改过先重新打包）。
    private func saveCopyToFilesApp() {
        store.prepareOutput { [self] ok in
            guard ok, let out = store.outputURL else {
                if sheet == nil {
                    store.errorMessage = store.exportError
                        ?? "导出文件不在了，重新导入一次再保存"
                }
                return
            }
            presentAfterSheetDismissed {
                if !PickerPresenter.presentExport(url: out, onSaved: {
                    store.exportSaved = true
                }) {
                    store.errorMessage = "保存界面没打开，稍后再试一次"
                }
            }
        }
    }

    private func shareOutput() {
        store.prepareOutput { [self] ok in
            guard ok, let out = store.outputURL else {
                if sheet == nil {
                    store.errorMessage = store.exportError
                        ?? "导出文件不在了，重新导入一次再分享"
                }
                return
            }
            presentAfterSheetDismissed {
                if !PickerPresenter.presentShare(
                    url: out, text: store.usageInstructionsText,
                    onShared: { store.shared = true }) {
                    store.errorMessage = "分享界面没打开，稍后再试一次"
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
            presentationToken += 1
            let token = presentationToken
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) {
                if token == presentationToken { action() }
            }
        }
    }
}
