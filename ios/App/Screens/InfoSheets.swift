import SwiftUI
import UIKit

// MARK: - 引导三帧 / 设置 / 说明 sheets（从零重写）

/// 开屏引导三帧：首次延迟呈现（根部 .task），未看完禁下滑关，
/// 重看时可下滑；点「开始」置 onboardingSeen 关闭。
struct OnboardingSheet: View {
    let ink: Ink
    @Binding var onboardingSeen: Bool
    @Binding var sheet: InfoSheet?
    @State private var pageIndex = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// 调试开关真生效：关了就不挂橙线（排查闪退用）。
    @AppStorage("debugDisableLines") private var debugDisableLines = false

    var body: some View {
        ZStack {
            ink.window.ignoresSafeArea()
            // 动态主题线只保留开屏引导，内容页已停常驻线；
            // debugDisableLines 开时整层不挂。
            if !debugDisableLines {
                OrangeLinesView().ignoresSafeArea()
            }
            VStack(spacing: 16) {
                HStack {
                    Text("\(pageIndex + 1) / 3")
                        .font(.system(size: UiSize.small).weight(.semibold))
                        .foregroundStyle(ink.secondary)
                    Spacer()
                    Button("跳过") {
                        onboardingSeen = true
                        sheet = nil
                    }
                    .font(.system(size: UiSize.body).weight(.semibold))
                    .frame(minWidth: 48, minHeight: UiSize.button)
                }
                .padding(.horizontal, 24)
                // 细线进度（不用圆点）
                GeometryReader { geo in
                    ZStack(alignment: .leading) {
                        Capsule().fill(ink.border)
                        Capsule().fill(ink.accent)
                            .frame(width: geo.size.width
                                   * CGFloat(pageIndex + 1) / 3)
                    }
                }
                .frame(height: 3)
                .padding(.horizontal, 24)
                TabView(selection: $pageIndex) {
                    page(title: "地图画导入",
                         body: "网易加密、解密 zip、.mcworld\n三种存档自动识别，加密自动解密",
                         frame: 0).tag(0)
                    page(title: "拼成一面墙",
                         body: "相同地图块只写一次，省体积\n背板可选，模板名进游戏填",
                         frame: 1).tag(1)
                    page(title: "挂进存档",
                         body: "另外导出不碰原存档；直接注入自动备份\n背包预置结构方块，进游戏直接加载",
                         frame: 2).tag(2)
                }
                .tabViewStyle(.page(indexDisplayMode: .never))
                .animation(reduceMotion ? nil : .easeInOut(duration: 0.25),
                           value: pageIndex)
                Button {
                    onboardingSeen = true
                    sheet = nil
                } label: {
                    Text("开始")
                        .frame(maxWidth: .infinity, minHeight: 52)
                }
                .buttonStyle(ProButtonStyle(background: ink.primary,
                                            foreground: .white,
                                            border: .clear,
                                            fillWidth: true))
                .padding(.horizontal, 24)
                .padding(.bottom, 24)
            }
        }
        .screenSheetChrome(detents: [.large])
        .interactiveDismissDisabled(false)
    }

    private func page(title: String, body: String,
                      frame: Int) -> some View {
        VStack(spacing: 12) {
            Spacer()
            // 每帧拼图格图案不同（主题线语言，无圆点）
            HStack(spacing: 8) {
                ForEach(0..<4, id: \.self) { i in
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill((i + frame) % 2 == 0
                              ? ink.accent : ink.accentBg)
                        .frame(width: 44, height: 44)
                        .overlay(RoundedRectangle(cornerRadius: 8,
                                                  style: .continuous)
                            .stroke(ink.border, lineWidth: 1))
                }
            }
            .accessibilityHidden(true)
            Text(title)
                .font(.system(.largeTitle, design: .serif).weight(.semibold))
            Text(body)
                .font(.system(size: UiSize.body))
                .foregroundStyle(ink.secondary)
                .multilineTextAlignment(.center)
                .lineSpacing(5)
            Spacer()
            Spacer()
        }
        .padding(.horizontal, 32)
    }
}

/// 设置 sheet：主题选择 + 外观深浅三选（与视图菜单同一 schemeChoice，
/// 与主题正交）+ 引导区
/// 三钮（关设置延迟 0.45s 换 sheet，防叠呈现）+ 版本行（长按露出调试开关）。
struct SettingsSheet: View {
    @ObservedObject var store: MapArtStore
    let ink: Ink
    @Binding var schemeChoice: Int
    @Binding var debugDisableLines: Bool
    @Binding var debugDisableOnboarding: Bool
    @Binding var sheet: InfoSheet?
    @State private var showDebug = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    sectionTitle("主题")
                    ThemePickerView()
                    sectionTitle("外观")
                    SegmentedRow(label: "深浅模式",
                                 selection: $schemeChoice,
                                 options: [(0, "跟随系统"), (1, "浅色"),
                                           (2, "深色")])
                    sectionTitle("记录")
                    navButton("导入历史", symbol: "clock.arrow.circlepath",
                              target: .history)
                    sectionTitle("引导")
                    navButton("重看开屏引导", symbol: "play.circle",
                              target: .onboarding)
                    navButton("使用说明", symbol: "questionmark.circle",
                              target: .help)
                    navButton("关于地图画导入", symbol: "info.circle",
                              target: .about)
                    if showDebug {
                        sectionTitle("调试开关")
                        Toggle("禁用开屏线条", isOn: $debugDisableLines)
                            .tint(ink.accent)
                        Toggle("禁用开屏引导自动弹出",
                               isOn: $debugDisableOnboarding)
                            .tint(ink.accent)
                    }
                    Text("地图画导入 v\(MapArtStore.appVersion)")
                        .font(.system(size: UiSize.small))
                        .foregroundStyle(ink.secondary)
                        .frame(maxWidth: .infinity, minHeight: UiSize.button)
                        .contentShape(Rectangle())
                        .onLongPressGesture { showDebug.toggle() }
                        .accessibilityHint("长按显示调试开关")
                }
                .padding(24)
                // 忙碌时设置控件全禁用，免得处理中途改主题/深浅。
                .disabled(store.busyMessage != nil)
            }
            .background(ink.panel)
            .navigationTitle("设置")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("关闭") { sheet = nil }
                        .frame(minWidth: 48, minHeight: 48)
                        .disabled(store.busyMessage != nil)
                }
            }
        }
        .screenSheetChrome(detents: [.medium, .large])
        .interactiveDismissDisabled(store.busyMessage != nil)
    }

    private func sectionTitle(_ text: String) -> some View {
        Text(text)
            .font(.system(size: UiSize.small).weight(.semibold))
            .foregroundStyle(ink.secondary)
    }

    private func navButton(_ title: String, symbol: String,
                           target: InfoSheet) -> some View {
        Button {
            sheet = nil
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) {
                sheet = target
            }
        } label: {
            Label(title, systemImage: symbol)
        }
        .buttonStyle(ProButtonStyle(background: ink.toolbarBg,
                                    foreground: .primary,
                                    border: ink.border,
                                    fillWidth: true))
    }
}

/// 纯文本说明 sheet（使用说明/关于/预计增量说明/去重说明共用）。
struct TextSheet: View {
    let ink: Ink
    let title: String
    let text: String
    @Binding var sheet: InfoSheet?

    var body: some View {
        NavigationStack {
            ScrollView {
                Text(text)
                    .font(.system(size: UiSize.body))
                    .lineSpacing(5)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(20)
            }
            .background(ink.panel)
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("关闭") { sheet = nil }
                        .frame(minWidth: 48, minHeight: 48)
                }
            }
        }
        .screenSheetChrome(detents: [.medium, .large])
    }
}

/// 说明文案（预计/去重带当前动态数值）。
@MainActor
enum InfoTexts {
    static var about: String {
        "地图画导入 v\(MapArtStore.appVersion)\n\n把图片拼成地图画墙，写入存档副本，生成结构模板，进游戏用结构方块一次加载整面墙。\n\n三种格式都能打开：网易加密存档（自动解密）、解密 zip、国际版 .mcworld；完成页导出三选一，默认跟随导入格式。默认另外导出、原存档不动；从应用文件区打开的存档可直接注入（先备份 .bak、失败回滚）。"
    }

    static let help = """
        1. 打开存档：网易加密存档、解密 zip、国际版 .mcworld 三种都能直接选，自动识别格式，网易加密的自动解密（不用先用存档解密）。「打开存档」是应用文件区浏览器（导入过的存档都在里面）；第一次导入外部存档用「文件 → 从文件 App 打开存档」。导入只写副本；打开过的存档会另外归档一份到应用文件区，方便下次打开——归档和导入是两件事，归档失败会提示、导入照常。
        2. 选择图片：应用文件区、相册或文件都可以；图存反了用「旋转 90°」。批量：选择图片菜单里「添加多张图片」从相册/文件多选进批量队列（最多 20 张，手机在项目页、平板在左面板），共用当前拼图设置逐张导入、只打包一次；每张画名取文件名，模板名 mapart:画名，撞名自动加 -2/-3；成功项移出队列，失败项留队列可重试，打包失败点「重新打包（批量）」只重打包不重复写入。
        3. 属性页调宽/高（各 1…16 块）、画质、适配、背板，填模板名和地图画名。预览就是游戏里的样子，点预览或图层格可以选块，捏合缩放画布。需要的话打开「背包预置方块（可选）」（默认关）：选隐藏方块、数量和放进背包哪一格，导入时替换塞进玩家背包（该格原物品会被替换掉）；选结构方块时结构名默认跟随本次模板名、预填加载模式和尺寸，进游戏拿出来放下就能加载。存档没有玩家记录时会跳过预置，导入照常，完成页会写明。
        4. 点「导入生成」，完成页选导出格式（网易加密版 / 解密 zip / 国际版 .mcworld，默认跟随导入格式）和写到哪里：默认另外导出（原存档不动，保存到应用文件区「导出」或文件 App，或分享）；从应用文件区打开的存档可直接注入写回原文件（二次确认，注入前自动备份 .bak、校验后原子替换、失败回滚，完成页可恢复备份），外部打开的存档只能另外导出。进游戏用结构方块填模板名加载整面墙（开了背包预置且成功时，背包里已经有预填好的结构方块）。

        文件浏览器：只能浏览应用自己的文件区（应用文件区 / 导入的存档 / 导入的图片 / 导出），不能浏览整个设备；外部文件先经系统选择器导入一次，之后都在应用文件区里。外部打开的存档拿不到原文件位置，只能另外导出；从应用文件区打开的才能直接注入。

        注意：先在空地试加载确认朝向再正式放，生成位置错了会覆盖那里的方块，游戏里没有撤销；结构方块需要创造 / OP 才能拿。

        界面：手机底部四页（项目/画布/属性/设置），菜单收进各页右上「更多」，横屏时画布沉浸显示；大屏三栏，标题栏可收起面板、专注画布、清空项目，主题与深浅色在设置页切换（主题预设或自定义颜色，背景、卡片、按钮、文字整套跟随）。拼图设置和命名会自动记住，关掉 App 重开还在（已选存档/图片要重新选，导入过的副本在应用文件区里）。

        图片带透明区域时，透明处导入后会变成黑色（地图画没有透明像素），预览里看到的就是最终效果。

        说明：为排查 iOS 26 启动闪退，当前版本暂未启用外接键盘快捷键与键盘「完成」栏；输入框可通过下滑页面收起键盘。
        """

    static func estimate(store: MapArtStore) -> String {
        let current = store.estimate >= 0
            ? "当前设置预计增量 \(fmtSignedBytes(store.estimate))\(store.backing == .none ? "" : "（含背板）")。"
            : "选好图片后这里会按当前设置算预计增量。"
        return """
        \(current)

        预计增量是导入后存档大约变大的体积，导入前先算体积账：块数越多越大；画质越低（4bit 省体积）每块越小；带背板会多一块结构体积；画面相同的地图块会去重复用，不重复占地方（见「工具 → 去重说明」）。

        这是估算，导入完成后的上次实际增量会显示在属性页和完成信息里。改了图或设置，重新导入生成才会更新，可以对照。
        """
    }

    static func dedup(store: MapArtStore) -> String {
        var text = """
        地图画的每一块都是一条地图记录。画面完全相同的块（比如大片纯色、重复图案）只写一条记录，其余块复用它，所以实际新增的记录数常常比块数少，存档增量也更小。

        导入完成后，属性页、状态栏和完成信息都会显示「新建 / 复用」各多少条。
        """
        if let result = store.result {
            text += "\n\n上次导入：新建 \(result.newMapCount) 条 · 复用 \(result.reusedMapCount) 条。"
        }
        return text
    }
}


/// 导入历史（设置 sheet 与手机设置页两入口）：上限 50，
/// 复制模板名/套用设置/再分享（查文件还在）/删单条/清空。
struct HistorySheet: View {
    @ObservedObject var store: MapArtStore
    let ink: Ink
    @Binding var sheet: InfoSheet?
    @State private var confirmingClearHistory = false
    @State private var shareError: String?

    var body: some View {
        NavigationStack {
            Group {
                if store.importHistory.isEmpty {
                    VStack(spacing: 12) {
                        Image(systemName: "clock.arrow.circlepath")
                            .font(.system(size: 36))
                            .foregroundStyle(ink.accent)
                        Text("还没有导入历史")
                            .foregroundStyle(ink.secondary)
                        Text("导入生成成功后会自动记在这里（最多 50 条）。")
                            .font(.system(size: UiSize.small))
                            .foregroundStyle(ink.secondary)
                            .multilineTextAlignment(.center)
                    }
                    .padding(24)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    List {
                        if let shareError {
                            Text(shareError)
                                .font(.system(size: UiSize.small)
                                    .weight(.medium))
                                .foregroundStyle(ink.danger)
                                .listRowBackground(ink.panel)
                        }
                        ForEach(store.importHistory) { entry in
                            historyRow(entry)
                                .listRowBackground(ink.panel)
                        }
                    }
                    .scrollContentBackground(.hidden)
                }
            }
            .background(ink.window)
            .navigationTitle("导入历史")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    if !store.importHistory.isEmpty {
                        Button("清空", role: .destructive) {
                            confirmingClearHistory = true
                        }
                        .frame(minWidth: 48, minHeight: 48)
                        .disabled(store.busyMessage != nil)
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("关闭") { sheet = nil }
                        .frame(minWidth: 48, minHeight: 48)
                }
            }
            .alert("清空导入历史？", isPresented: $confirmingClearHistory) {
                Button("取消", role: .cancel) {}
                Button("清空", role: .destructive) {
                    store.clearImportHistory()
                }
            } message: {
                Text("只删历史记录，不删已导出的存档文件。")
            }
        }
        .screenSheetChrome(detents: [.medium, .large])
        .interactiveDismissDisabled(store.busyMessage != nil)
    }

    private func summary(_ entry: ImportHistoryEntry) -> String {
        let format = SaveFormat(rawValue: entry.exportFormatRaw)
            ?? .decryptedZip
        let backing: MapArtEngine.Backing = entry.backingIndex == 1
            ? .quartz : (entry.backingIndex == 2 ? .none : .smoothStone)
        return "\(entry.gridW)×\(entry.gridH) · "
            + ScreenLabels.quant(entry.quantBits)
            + " · 背板" + ScreenLabels.backing(backing)
            + " · " + format.exportLabel
            + (entry.injectedFormatRaw == entry.exportFormatRaw
               ? " · 已注入" : " · 未注入")
    }

    private func historyRow(_ entry: ImportHistoryEntry) -> some View {
        let fileExists = entry.outputPath.map {
            FileManager.default.fileExists(atPath: $0)
        } ?? false
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(entry.templateName)
                        .font(.system(size: UiSize.body)
                            .weight(.semibold))
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Text("\(entry.artName) · \(summary(entry))")
                        .font(.system(size: UiSize.small))
                        .foregroundStyle(ink.secondary)
                        .lineLimit(2)
                    Text(entry.date.formatted(
                        date: .abbreviated, time: .shortened)
                         + " · " + entry.outputName
                         + (fileExists ? "" : " · 文件已不在"))
                        .font(.system(size: UiSize.small))
                        .foregroundStyle(fileExists ? ink.secondary
                                                    : ink.danger)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                Spacer(minLength: 0)
                Button(role: .destructive) {
                    store.deleteHistoryEntry(entry)
                } label: {
                    Image(systemName: "trash")
                        .frame(width: 48, height: 48)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(store.busyMessage != nil)
                .accessibilityLabel("删除这条历史")
            }
            HStack(spacing: 8) {
                Button("复制模板名") {
                    UIPasteboard.general.string = entry.templateName
                    store.noticeMessage = "已复制模板名"
                    Haptics.success()
                }
                Button("套用") {
                    store.applyHistoryEntry(entry)
                    sheet = nil
                }
                Button(fileExists ? "再分享" : "文件已不在") {
                    reshare(entry)
                }
                .disabled(!fileExists)
            }
            .font(.system(size: UiSize.small).weight(.semibold))
            .foregroundStyle(ink.accent)
            .frame(minHeight: 48)
            .disabled(store.busyMessage != nil)
        }
        .padding(.vertical, 4)
    }

    private func reshare(_ entry: ImportHistoryEntry) {
        guard let path = entry.outputPath,
              FileManager.default.fileExists(atPath: path) else {
            shareError = "「\(entry.outputName)」已不在应用文件区，没法再分享；套用设置重新导入一次。"
            return
        }
        shareError = nil
        let url = URL(fileURLWithPath: path)
        let text = store.usageInstructionsText(for: entry)
        sheet = nil
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) {
            if !PickerPresenter.presentShare(url: url, text: text,
                                             onShared: {}) {
                store.errorMessage = "分享界面没打开，稍后再试一次"
            }
        }
    }
}
