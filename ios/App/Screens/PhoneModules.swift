import SwiftUI

// MARK: - iPhone 模块化原生界面
//
// 手机不再是桌面三栏压缩版：原生 TabView（系统 Liquid Glass 底栏）
// 四页分组，每页原生 NavigationStack + List/Form/Section，功能按模块
// 独立成 Section/独立 View，状态共享同一 MapArtStore：
//   项目页 = 打开存档模块 + 选择图片模块 + 项目概览 + 图层格模块
//   画布页 = 画布模块（预览/点选/捏合）+ 导入生成模块
//   属性页 = 拼图设置 + 命名 + 背包预置 + 增量 + 导入/完成导出模块
//   设置页 = 外观/引导/说明/清空（原生 Form，调试长按版本号露出）
// 菜单七组全部收进各页右上原生「更多」Menu，一项不丢。
// 不自研仿原生控件：Tab/导航/列表/表单/步进/开关/滑杆/菜单全系统原生，
// 主题线只作背景点缀（开屏引导，allowsHitTesting false）。

enum PhoneTab: Hashable {
    case project, canvas, property, settings
}

struct PhoneRootView: View {
    @ObservedObject var store: MapArtStore
    let ink: Ink
    let actions: ScreenActions
    @Binding var selectedCol: Int
    @Binding var selectedRow: Int
    @Binding var zoom: CGFloat
    @Binding var baseZoom: CGFloat
    @Binding var sheet: InfoSheet?
    @Binding var schemeChoice: Int
    @Binding var debugDisableLines: Bool
    @Binding var debugDisableOnboarding: Bool
    /// tab 状态上提 ContentView：跨档位（横竖/分屏）切回不丢页。
    @Binding var tab: PhoneTab
    @State private var focusCanvas = false
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// iPhone 横屏：画布沉浸（藏底栏与导入模块），其余页照常。
    private var landscapeImmersive: Bool {
        verticalSizeClass == .compact && tab == .canvas
    }

    var body: some View {
        TabView(selection: $tab) {
            Tab("项目", systemImage: "folder", value: PhoneTab.project) {
                ProjectModulePage(store: store, ink: ink, actions: actions,
                                  sheet: $sheet,
                                  selectedCol: $selectedCol,
                                  selectedRow: $selectedRow)
            }
            Tab("画布", systemImage: "map", value: PhoneTab.canvas) {
                CanvasModulePage(store: store, ink: ink, actions: actions,
                                 sheet: $sheet,
                                 selectedCol: $selectedCol,
                                 selectedRow: $selectedRow,
                                 zoom: $zoom, baseZoom: $baseZoom,
                                 focusCanvas: $focusCanvas)
            }
            Tab("属性", systemImage: "slider.horizontal.3",
                value: PhoneTab.property) {
                PropertyModulePage(store: store, ink: ink, actions: actions,
                                   sheet: $sheet)
            }
            Tab("设置", systemImage: "gearshape", value: PhoneTab.settings) {
                SettingsModulePage(store: store, ink: ink, actions: actions,
                                   sheet: $sheet,
                                   schemeChoice: $schemeChoice,
                                   debugDisableLines: $debugDisableLines,
                                   debugDisableOnboarding:
                                       $debugDisableOnboarding)
            }
        }
        .toolbar((focusCanvas || landscapeImmersive) && tab == .canvas ? .hidden : .visible,
                 for: .tabBar)
        .font(.system(size: UiSize.body))
        .animation(reduceMotion ? nil
                   : .spring(response: 0.35, dampingFraction: 0.88),
                   value: tab)
        .overlay(alignment: .bottom) {
            // iPhone 横屏画布极简悬浮栏：底栏/导航栏沉浸藏起时，
            // 切页 + 导入 + 退出专注不丢（不藏死）。
            if landscapeImmersive || (focusCanvas && tab == .canvas) {
                landscapeFloatingBar
            }
        }
    }

    private var landscapeFloatingBar: some View {
        HStack(spacing: 8) {
            floatingTabButton("项目", tab: .project)
            floatingTabButton("属性", tab: .property)
            floatingTabButton("设置", tab: .settings)
            Button {
                store.doImport()
            } label: {
                Label("导入", systemImage: "square.grid.3x3.fill")
                    .font(.system(size: UiSize.small).weight(.semibold))
                    .frame(minWidth: 48, minHeight: 48)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .foregroundStyle(store.canImport ? ink.accent : ink.secondary)
            .disabled(!store.canImport)
            if focusCanvas {
                Button {
                    Haptics.tap()
                    focusCanvas = false
                } label: {
                    Image(systemName:
                          "arrow.down.right.and.arrow.up.left")
                        .frame(width: 48, height: 48)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("退出专注画布")
            }
        }
        .padding(.horizontal, 12)
        .background(ink.panel, in: Capsule())
        .overlay(Capsule().stroke(ink.border, lineWidth: 1))
        .shadow(color: .black.opacity(0.18), radius: 12, y: 4)
        .padding(.bottom, 12)
    }

    private func floatingTabButton(_ title: String,
                                   tab target: PhoneTab) -> some View {
        Button {
            Haptics.selection()
            tab = target
        } label: {
            Text(title)
                .font(.system(size: UiSize.small).weight(.semibold))
                .frame(minWidth: 48, minHeight: 48)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(ink.text)
        .accessibilityLabel("切到\(title)页")
    }
}

// MARK: - 更多菜单（桌面菜单七组全收进来，一项不丢）

struct PhoneMoreMenu: View {
    @ObservedObject var store: MapArtStore
    let actions: ScreenActions
    @Binding var sheet: InfoSheet?
    var zoomActions: (() -> Void)? = nil

    var body: some View {
        Menu {
            Section("文件") {
                Button { actions.openSave() } label: {
                    Label("打开存档…", systemImage: "archivebox")
                }
                Button { actions.openSaveFromFilesApp() } label: {
                    Label("从文件 App 打开存档…", systemImage: "folder")
                }
                Menu("选择图片") { ImageSourceMenuItems(actions: actions) }
            }
            Section("编辑") {
                Button { store.rotateImage() } label: {
                    Label("旋转 90°", systemImage: "rotate.right")
                }
                .disabled(store.sourceImage == nil || store.rotating
                          || store.busyMessage != nil)
                Button { store.copyTemplateName() } label: {
                    Label(store.result == nil ? "复制模板名（输入的）" : "复制模板名",
                          systemImage: "doc.on.doc")
                }
                Button { store.resetSettings() } label: {
                    Label("重置拼图设置（含命名与预置）",
                          systemImage: "arrow.counterclockwise")
                }
                .disabled(store.busyMessage != nil)
            }
            Section("导入 / 导出") {
                Button { store.doImport() } label: {
                    Label("导入生成", systemImage: "square.grid.3x3.fill")
                }
                .disabled(!store.canImport)
                Button { store.doBatchImport() } label: {
                    Label("批量导入生成（\(store.batchQueue.count) 张）",
                          systemImage: "photo.on.rectangle.angled")
                }
                .disabled(!store.canBatchImport)
                if store.hasBatchPendingPack {
                    Button { store.repackBatch() } label: {
                        Label("重新打包（批量）",
                              systemImage: "shippingbox")
                    }
                    .disabled(store.busyMessage != nil)
                }
                Button { sheet = .done } label: {
                    Label("查看导入结果", systemImage: "checkmark.circle")
                }
                .disabled(store.result == nil)
                Button { actions.saveCopy() } label: {
                    Label("保存副本到应用文件区…",
                          systemImage: "square.and.arrow.down")
                }
                .disabled(store.result == nil || store.busyMessage != nil)
                Button { actions.saveCopyToFilesApp() } label: {
                    Label("保存到文件 App…", systemImage: "folder")
                }
                .disabled(store.result == nil || store.busyMessage != nil)
                Button { actions.shareOutput() } label: {
                    Label("分享", systemImage: "square.and.arrow.up")
                }
                .disabled(store.result == nil || store.busyMessage != nil)
                if store.canInject && store.backupAvailable {
                    Button { sheet = .done } label: {
                        Label("恢复备份…", systemImage: "arrow.counterclockwise")
                    }
                }
            }
            Section("工具") {
                Button { store.applyRecommendedGrid() } label: {
                    Label("按图片比例推荐尺寸", systemImage: "aspectratio")
                }
                .disabled(store.sourceImage == nil
                          || store.busyMessage != nil)
                Button { store.refreshPreview() } label: {
                    Label("重新计算预览", systemImage: "arrow.clockwise")
                }
                .disabled(store.sourceImage == nil)
                Button("清空已选存档与图片") { store.clearSelectedFiles() }
                    .disabled((store.saveLabel == nil
                               && store.sourceImage == nil)
                              || store.busyMessage != nil)
                if let zoomActions {
                    Button("缩放 100%") { zoomActions() }
                }
            }
            Section("说明") {
                Button { sheet = .estimate } label: {
                    Label("预计增量说明", systemImage: "chart.bar")
                }
                Button { sheet = .dedup } label: {
                    Label("去重说明", systemImage: "square.on.square")
                }
                Button { sheet = .help } label: {
                    Label("使用说明", systemImage: "questionmark.circle")
                }
                Button { sheet = .about } label: {
                    Label("关于地图画导入", systemImage: "info.circle")
                }
            }
            Section {
                Button(role: .destructive) { actions.requestClear() } label: {
                    Label("清空项目…", systemImage: "trash")
                }
                .disabled(store.busyMessage != nil)
            }
        } label: {
            Image(systemName: "ellipsis.circle")
        }
        .accessibilityLabel("更多")
    }
}

// MARK: - 项目页（打开存档 / 选择图片 / 概览 / 图层格模块）

struct ProjectModulePage: View {
    @ObservedObject var store: MapArtStore
    let ink: Ink
    let actions: ScreenActions
    @Binding var sheet: InfoSheet?
    @Binding var selectedCol: Int
    @Binding var selectedRow: Int

    var body: some View {
        NavigationStack {
            List {
                SaveModule(store: store, ink: ink, actions: actions)
                ImageModule(store: store, ink: ink, actions: actions)
                BatchQueueModule(store: store, ink: ink,
                                 actions: actions)
                OverviewModule(store: store, ink: ink)
                Section("图层 / 地图块") {
                    TileGridView(store: store, ink: ink,
                                 selectedCol: $selectedCol,
                                 selectedRow: $selectedRow)
                    Text("已选 \(selectedRow)-\(selectedCol)（行-列）")
                        .font(.system(size: UiSize.small))
                        .foregroundStyle(ink.secondary)
                }
            }
            .scrollContentBackground(.hidden)
            .background(ink.window)
            .listRowBackground(ink.panel)
            .navigationTitle("项目")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    PhoneMoreMenu(store: store, actions: actions,
                                  sheet: $sheet)
                }
            }
        }
    }
}

/// 打开存档模块。
struct SaveModule: View {
    @ObservedObject var store: MapArtStore
    let ink: Ink
    let actions: ScreenActions

    var body: some View {
        Section("打开存档") {
            Button { actions.openSave() } label: {
                Label(store.saveLabel.map {
                    ScreenLabels.splitLabel($0, specCount: 3).name
                } ?? "打开存档（应用文件区）", systemImage: "archivebox")
            }
            if let label = store.saveLabel {
                Text(ScreenLabels.splitLabel(label, specCount: 3).spec)
                    .font(.system(size: UiSize.small))
                    .foregroundStyle(ink.secondary)
            }
            Button { actions.openSaveFromFilesApp() } label: {
                Label("从文件 App 打开存档…", systemImage: "folder")
            }
        }
    }
}

/// 选择图片模块（三来源 + 旋转）。
struct ImageModule: View {
    @ObservedObject var store: MapArtStore
    let ink: Ink
    let actions: ScreenActions

    var body: some View {
        Section("选择图片") {
            Menu {
                ImageSourceMenuItems(actions: actions)
            } label: {
                Label(store.imageLabel.map {
                    ScreenLabels.splitLabel($0, specCount: 1).name
                } ?? "选择图片", systemImage: "photo")
            }
            if let label = store.imageLabel {
                Text(ScreenLabels.splitLabel(label, specCount: 1).spec)
                    .font(.system(size: UiSize.small))
                    .foregroundStyle(ink.secondary)
            }
            Button { store.rotateImage() } label: {
                Label(store.rotating ? "旋转中…" : "旋转 90°",
                      systemImage: "rotate.right")
            }
            .disabled(store.sourceImage == nil || store.rotating
                      || store.busyMessage != nil)
        }
    }
}

/// 项目概览模块（拼图与命名只读汇总，改在属性页）。
struct OverviewModule: View {
    @ObservedObject var store: MapArtStore
    let ink: Ink

    var body: some View {
        Section("项目概览") {
            LabeledContent("尺寸", value: "\(store.gridW) × \(store.gridH)")
            LabeledContent("画质", value: ScreenLabels.quant(store.quantBits))
            LabeledContent("适配",
                           value: ScreenLabels.adapt(store.adapt)
                               + (store.adapt == .fit
                                  ? " · 边色\(ScreenLabels.border(store.borderChoice))"
                                  : ""))
            LabeledContent("背板", value: ScreenLabels.backing(store.backing))
            LabeledContent("背包预置",
                           value: store.presetEnabled
                               ? "\(MapArtEngine.InventoryPreset.label(for: store.presetBlockId)) · \(MapArtEngine.InventoryPreset.slotLabel(store.presetSlot)) ×\(store.presetCount)"
                               : "关")
            LabeledContent("模板", value: store.normalizedTemplateName)
            LabeledContent("画名",
                           value: "\(store.effectiveArtName) \(ScreenLabels.numberingRange(w: store.gridW, h: store.gridH))")
        }
    }
}

// MARK: - 画布页（画布模块 + 导入生成模块）

struct CanvasModulePage: View {
    @ObservedObject var store: MapArtStore
    let ink: Ink
    let actions: ScreenActions
    @Binding var sheet: InfoSheet?
    @Binding var selectedCol: Int
    @Binding var selectedRow: Int
    @Binding var zoom: CGFloat
    @Binding var baseZoom: CGFloat
    @Binding var focusCanvas: Bool
    @Environment(\.verticalSizeClass) private var verticalSizeClass

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                CanvasPanel(store: store, ink: ink, actions: actions,
                            selectedCol: $selectedCol,
                            selectedRow: $selectedRow,
                            zoom: $zoom, baseZoom: $baseZoom)
                if !focusCanvas && verticalSizeClass != .compact {
                    ImportModule(store: store, ink: ink, actions: actions)
                        .padding(.horizontal, UiSize.page)
                        .padding(.vertical, UiSize.spacing)
                }
            }
            .navigationTitle(store.sourceImage != nil
                             || store.saveLabel != nil
                             ? store.effectiveArtName : "画布")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar(verticalSizeClass == .compact ? .hidden : .visible,
                     for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button {
                        Haptics.tap()
                        focusCanvas.toggle()
                    } label: {
                        Image(systemName: focusCanvas
                              ? "arrow.down.right.and.arrow.up.left"
                              : "arrow.up.left.and.arrow.down.right")
                            .frame(width: 48, height: 48)
                            .contentShape(Rectangle())
                    }
                    .accessibilityLabel(focusCanvas ? "退出专注画布"
                                                    : "专注画布")
                }
                ToolbarItem(placement: .topBarTrailing) {
                    PhoneMoreMenu(store: store, actions: actions,
                                  sheet: $sheet,
                                  zoomActions: {
                                      zoom = 1
                                      baseZoom = 1
                                  })
                }
            }
        }
    }
}

/// 导入生成模块（缺项提示 + 主钮 + 预计增量）。
struct ImportModule: View {
    @ObservedObject var store: MapArtStore
    let ink: Ink
    let actions: ScreenActions

    var body: some View {
        VStack(spacing: UiSize.spacing) {
            if let missing = store.importHint {
                Text(missing)
                    .font(.system(size: UiSize.small))
                    .foregroundStyle(ink.amberText)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            HStack(spacing: UiSize.spacing) {
                VStack(alignment: .leading, spacing: 0) {
                    Text("预计增量")
                        .font(.system(size: UiSize.small))
                        .foregroundStyle(ink.secondary)
                    Text(store.estimate == -1 ? "—"
                         : fmtSignedBytes(store.estimate))
                        .font(.system(size: UiSize.title).weight(.semibold))
                        .foregroundStyle(ink.accent)
                }
                Button { store.doImport() } label: {
                    Label("导入生成", systemImage: "square.grid.3x3.fill")
                        .frame(maxWidth: .infinity, minHeight: 48)
                }
                .buttonStyle(ProButtonStyle(background: ink.primary,
                                            foreground: .white,
                                            border: .clear,
                                            fillWidth: true))
                .disabled(!store.canImport)
            }
            if !store.batchQueue.isEmpty || store.hasBatchPendingPack {
                if store.hasBatchPendingPack {
                    Button { store.repackBatch() } label: {
                        Label("重新打包（批量）",
                              systemImage: "shippingbox")
                            .frame(maxWidth: .infinity, minHeight: 48)
                    }
                    .buttonStyle(ProButtonStyle(
                        background: ink.primary, foreground: .white,
                        border: .clear, fillWidth: true))
                    .disabled(store.busyMessage != nil)
                }
                Button { store.doBatchImport() } label: {
                    Label("批量导入生成（\(store.batchQueue.count) 张）",
                          systemImage: "photo.on.rectangle.angled")
                        .frame(maxWidth: .infinity, minHeight: 48)
                }
                .buttonStyle(ProButtonStyle(background: ink.toolbarBg,
                                            foreground: .primary,
                                            border: ink.border,
                                            fillWidth: true))
                .disabled(!store.canBatchImport)
            }
        }
    }

}

// MARK: - 属性页（拼图设置 / 命名 / 背包预置 / 增量 / 完成导出模块）

struct PropertyModulePage: View {
    @ObservedObject var store: MapArtStore
    let ink: Ink
    let actions: ScreenActions
    @Binding var sheet: InfoSheet?

    var body: some View {
        NavigationStack {
            Form {
                PuzzleSettingsModule(store: store)
                Section("拼图预设收藏") {
                    PuzzlePresetSection(store: store, ink: ink)
                        .listRowInsets(EdgeInsets())
                }
                NamingModule(store: store, ink: ink)
                Section("背包预置") {
                    PresetSection(store: store, ink: ink)
                        .listRowInsets(EdgeInsets())
                }
                EstimateModule(store: store, ink: ink)
                Section {
                    ImportModule(store: store, ink: ink, actions: actions)
                }
                ExportModule(store: store, ink: ink, actions: actions, sheet: $sheet)
            }
            .scrollContentBackground(.hidden)
            .background(ink.window)
            .listRowBackground(ink.panel)
            .navigationTitle("属性")
            .navigationBarTitleDisplayMode(.inline)
            .disabled(store.busyMessage != nil)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    PhoneMoreMenu(store: store, actions: actions,
                                  sheet: $sheet)
                }
            }
        }
    }
}

/// 原生单选行组（系统设置同款勾选行，不自研分段控件）。
struct ChoiceRows<T: Hashable>: View {
    @Environment(\.themeRevision) private var themeRevision
    let options: [(T, String)]
    @Binding var selection: T
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        if dynamicTypeSize >= .accessibility1 {
            // 大字体分段会截断，回勾选行。
            checkRows
        } else {
            Picker("", selection: $selection) {
                ForEach(options, id: \.1) { option in
                    Text(option.1).tag(option.0)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(minHeight: UiSize.button)
        }
    }

    private var checkRows: some View {
        ForEach(options, id: \.1) { option in
            Button {
                Haptics.selection()
                selection = option.0
            } label: {
                HStack {
                    Text(option.1)
                        .foregroundStyle(Palette.text(colorScheme))
                    Spacer()
                    if selection == option.0 {
                        Image(systemName: "checkmark")
                            .foregroundStyle(Palette.accent(colorScheme))
                            .fontWeight(.semibold)
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(selection == option.0
                                    ? .isSelected : [])
        }
    }
}

/// 拼图设置模块（原生步进/滑杆/勾选行）。
struct PuzzleSettingsModule: View {
    @ObservedObject var store: MapArtStore

    var body: some View {
        Section("拼图设置") {
            Stepper(value: $store.gridW, in: 1...16) {
                LabeledContent("宽（块）", value: "\(store.gridW)")
            }
            Slider(value: Binding(
                get: { Double(store.gridW) },
                set: { store.gridW = Int($0.rounded()) }),
                   in: 1...16, step: 1)
                .accessibilityLabel("宽滑杆")
                .accessibilityValue("\(store.gridW) 块")
            Stepper(value: $store.gridH, in: 1...16) {
                LabeledContent("高（块）", value: "\(store.gridH)")
            }
            Button { store.applyRecommendedGrid() } label: {
                Label("按图片比例推荐尺寸", systemImage: "aspectratio")
            }
            .disabled(store.sourceImage == nil || store.busyMessage != nil)
        }
        Section("画质 · \(ScreenLabels.quant(store.quantBits))") {
            ChoiceRows(options: [(8, "原图"), (5, "均衡"), (4, "省体积")],
                       selection: $store.quantBits)
        }
        Section("适配") {
            ChoiceRows(options: [(AdaptMode.crop, "裁剪"),
                                 (AdaptMode.fit, "留边"),
                                 (AdaptMode.stretch, "拉伸")],
                       selection: $store.adapt)
        }
        if store.adapt == .fit {
            Section("边色") {
                ChoiceRows(options: [(0, "平均色"), (1, "黑"), (2, "白")],
                           selection: $store.borderChoice)
            }
        }
        Section("背板") {
            ChoiceRows(options: [(MapArtEngine.Backing.smoothStone,
                                  "平滑石头"),
                                 (MapArtEngine.Backing.quartz, "石英块"),
                                 (MapArtEngine.Backing.none, "无")],
                       selection: $store.backing)
        }
    }
}

/// 命名模块（模板名/画名 + 校验提示）。
struct NamingModule: View {
    @ObservedObject var store: MapArtStore
    let ink: Ink

    var body: some View {
        Section("命名") {
            LabeledContent("模板名") {
                TextField("mapart:海报1", text: $store.templateName)
                    .multilineTextAlignment(.trailing)
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
                    .submitLabel(.done)
            }
            if let nameError = store.templateNameError {
                Text(nameError)
                    .font(.system(size: UiSize.small))
                    .foregroundStyle(ink.danger)
            } else if store.pendingMatches {
                Text("已写入存档副本，再点导入只重新打包")
                    .font(.system(size: UiSize.small))
                    .foregroundStyle(ink.secondary)
            } else if store.templateNameTaken {
                Text("存档里已有同名模板，换个名字")
                    .font(.system(size: UiSize.small))
                    .foregroundStyle(ink.danger)
            }
            LabeledContent("地图画名") {
                TextField("海报1", text: $store.artName)
                    .multilineTextAlignment(.trailing)
                    .autocorrectionDisabled()
                    .submitLabel(.done)
            }
            Text("每张自动编号 \(ScreenLabels.numberingRange(w: store.gridW, h: store.gridH))（行-列）")
                .font(.system(size: UiSize.small))
                .foregroundStyle(ink.secondary)
            if let nameError = store.artNameError {
                Text(nameError)
                    .font(.system(size: UiSize.small))
                    .foregroundStyle(ink.danger)
            }
        }
    }
}

/// 增量模块（预计/实际/去重/预置结果）。
struct EstimateModule: View {
    @ObservedObject var store: MapArtStore
    let ink: Ink

    var body: some View {
        Section("增量") {
            LabeledContent("预计增量",
                           value: store.sourceImage == nil ? "—"
                               : store.estimate == -1 ? "计算中…"
                               : fmtSignedBytes(store.estimate)
                                   + (store.backing == .none
                                      ? "" : "（含背板）"))
            LabeledContent("上次实际增量",
                           value: store.result.map {
                               fmtSignedBytes($0.dbDeltaBytes)
                           } ?? "—")
            if let result = store.result {
                Text("地图记录：新建 \(result.newMapCount) 条 · 复用 \(result.reusedMapCount) 条")
                    .font(.system(size: UiSize.small))
                    .foregroundStyle(ink.secondary)
                if result.inventoryPreset.enabled {
                    Text("背包预置：\(result.inventoryPreset.summary)")
                        .font(.system(size: UiSize.small))
                        .foregroundStyle(ink.secondary)
                }
            }
        }
    }
}

/// 完成导出模块（保存/分享/完成信息/复制模板名）。
struct ExportModule: View {
    @ObservedObject var store: MapArtStore
    let ink: Ink
    let actions: ScreenActions
    @Binding var sheet: InfoSheet?

    var body: some View {
        Section("完成导出") {
            Button { actions.saveCopy() } label: {
                Label(store.exportSaved ? "已保存副本（可再保存）"
                                        : "保存副本",
                      systemImage: "square.and.arrow.down")
            }
            .disabled(store.result == nil || store.busyMessage != nil)
            Button { actions.saveCopyToFilesApp() } label: {
                Label("保存到文件 App…", systemImage: "folder")
            }
            .disabled(store.result == nil || store.busyMessage != nil)
            Button { actions.shareOutput() } label: {
                Label("分享", systemImage: "square.and.arrow.up")
            }
            .disabled(store.result == nil || store.busyMessage != nil)
            if store.result != nil {
                Button { actions.showDone() } label: {
                    Label("查看完成信息", systemImage: "checkmark.circle")
                }
                Button { store.copyTemplateName() } label: {
                    Label("复制模板名", systemImage: "doc.on.doc")
                }
            }
            Text("导入只写存档副本。完成页可选导出格式（网易加密 / 解密 zip / .mcworld，默认跟随导入格式）；默认另外导出、原存档不动，应用文件区的存档也可直接注入（先备份 .bak）。")
                .font(.system(size: UiSize.small))
                .foregroundStyle(ink.secondary)
        }
    }
}

// MARK: - 设置页（原生 Form，独立页不再是 sheet）

struct SettingsModulePage: View {
    @ObservedObject var store: MapArtStore
    let ink: Ink
    let actions: ScreenActions
    @Binding var sheet: InfoSheet?
    @Binding var schemeChoice: Int
    @Binding var debugDisableLines: Bool
    @Binding var debugDisableOnboarding: Bool
    @State private var showDebug = false

    var body: some View {
        NavigationStack {
            Form {
                Section("主题") {
                    ThemePickerView()
                }
                Section("外观") {
                    ChoiceRows(options: [(0, "跟随系统"), (1, "浅色"),
                                         (2, "深色")],
                               selection: $schemeChoice)
                }
                Section("记录") {
                    Button { sheet = .history } label: {
                        Label("导入历史",
                              systemImage: "clock.arrow.circlepath")
                    }
                }
                Section("引导与说明") {
                    Button { sheet = .onboarding } label: {
                        Label("重看开屏引导", systemImage: "play.circle")
                    }
                    Button { sheet = .help } label: {
                        Label("使用说明",
                              systemImage: "questionmark.circle")
                    }
                    Button { sheet = .about } label: {
                        Label("关于地图画导入", systemImage: "info.circle")
                    }
                    Button { sheet = .estimate } label: {
                        Label("预计增量说明", systemImage: "chart.bar")
                    }
                    Button { sheet = .dedup } label: {
                        Label("去重说明", systemImage: "square.on.square")
                    }
                }
                if showDebug {
                    Section("调试开关") {
                        Toggle("禁用开屏线条", isOn: $debugDisableLines)
                        Toggle("禁用开屏引导自动弹出",
                               isOn: $debugDisableOnboarding)
                    }
                }
                Section {
                    Button(role: .destructive) {
                        actions.requestClear()
                    } label: {
                        Label("清空项目…", systemImage: "trash")
                    }
                    .disabled(store.busyMessage != nil)
                }
                Section {
                    Text("地图画导入 v\(MapArtStore.appVersion)")
                        .font(.system(size: UiSize.small))
                        .foregroundStyle(ink.secondary)
                        .frame(maxWidth: .infinity, minHeight: UiSize.button)
                        .contentShape(Rectangle())
                        .onLongPressGesture { showDebug.toggle() }
                        .accessibilityHint("长按显示调试开关")
                }
            }
            .scrollContentBackground(.hidden)
            .background(ink.window)
            .listRowBackground(ink.panel)
            .navigationTitle("设置")
            .navigationBarTitleDisplayMode(.inline)
            // 忙碌时设置控件禁用（根遮罩外再加一层口径）。
            .disabled(store.busyMessage != nil)
        }
    }
}
