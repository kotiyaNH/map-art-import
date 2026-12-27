import SwiftUI

// MARK: - 引导三帧 / 设置 / 说明 sheets（从零重写）

/// 开屏引导三帧：首次延迟呈现（根部 .task），未看完禁下滑关，
/// 重看时可下滑；点「开始」置 onboardingSeen 关闭。
struct OnboardingSheet: View {
    let ink: Ink
    @Binding var onboardingSeen: Bool
    @Binding var sheet: InfoSheet?

    var body: some View {
        ZStack {
            ink.window.ignoresSafeArea()
            OrangeLinesView().ignoresSafeArea()
            VStack(spacing: 16) {
                TabView {
                    page(title: "地图画导入",
                         body: "网易加密、解密 zip、.mcworld\n三种存档自动识别，加密自动解密")
                    page(title: "拼成一面墙",
                         body: "相同地图块只写一次，省体积\n背板可选，模板名进游戏填")
                    page(title: "挂进存档",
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
                .buttonStyle(ProButtonStyle(background: ink.primary,
                                            foreground: .white,
                                            border: .clear,
                                            fillWidth: true))
                .padding(.horizontal, 24)
                .padding(.bottom, 24)
            }
        }
        .screenSheetChrome(detents: [.large])
        .interactiveDismissDisabled(!onboardingSeen)
    }

    private func page(title: String, body: String) -> some View {
        VStack(spacing: 12) {
            Spacer()
            Text(title)
                .font(.system(.largeTitle, design: .serif).weight(.semibold))
            Text(body)
                .font(.callout)
                .foregroundStyle(ink.secondary)
                .multilineTextAlignment(.center)
                .lineSpacing(5)
            Spacer()
            Spacer()
        }
        .padding(.horizontal, 32)
    }
}

/// 设置 sheet：外观深浅三选（与视图菜单同一 schemeChoice）+ 引导区
/// 三钮（关设置延迟 0.45s 换 sheet，防叠呈现）+ 调试二分 + 版本行。
struct SettingsSheet: View {
    let ink: Ink
    @Binding var schemeChoice: Int
    @Binding var debugDisableLines: Bool
    @Binding var debugDisableOnboarding: Bool
    @Binding var sheet: InfoSheet?

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    sectionTitle("外观")
                    SegmentedRow(label: "深浅模式",
                                 selection: $schemeChoice,
                                 options: [(0, "跟随系统"), (1, "浅色"),
                                           (2, "深色")])
                    sectionTitle("引导")
                    navButton("重看开屏引导", symbol: "play.circle",
                              target: .onboarding)
                    navButton("使用说明", symbol: "questionmark.circle",
                              target: .help)
                    navButton("关于地图画导入", symbol: "info.circle",
                              target: .about)
                    sectionTitle("调试二分（闪退定位）")
                    Toggle("禁用橙线背景", isOn: $debugDisableLines)
                        .tint(ink.accent)
                    Toggle("禁用开屏引导自动弹出",
                           isOn: $debugDisableOnboarding)
                        .tint(ink.accent)
                    Text("地图画导入 v\(MapArtStore.appVersion)")
                        .font(.caption)
                        .foregroundStyle(ink.secondary)
                        .frame(maxWidth: .infinity, alignment: .center)
                }
                .padding(24)
            }
            .background(ink.panel)
            .navigationTitle("设置")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("关闭") { sheet = nil }
                }
            }
        }
        .screenSheetChrome(detents: [.medium, .large])
    }

    private func sectionTitle(_ text: String) -> some View {
        Text(text)
            .font(.footnote.weight(.semibold))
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
                    .font(.callout)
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
        1. 打开存档：网易加密存档、解密 zip、国际版 .mcworld 三种都能直接选，按 db 魔数自动识别，网易加密的自动解密（不用先用存档解密）。「打开存档」是应用文件区浏览器（导入过的存档都在里面）；第一次导入外部存档用「文件 → 从文件 App 打开存档」。导入只写副本，导入的副本会存进应用文件区方便下次打开。
        2. 选择图片：应用文件区、相册或文件都可以；图存反了用「旋转 90°」。
        3. 属性页（iPad 右面板）调宽/高（各 1…16 块）、画质、适配、背板，填模板名和地图画名。预览就是游戏内像素（最近邻渲染），点预览或左面板图层格可以选块，捏合缩放画布。需要的话打开「背包预置方块」（默认关）：选隐藏方块、数量和放进背包哪一格，导入时替换塞进玩家背包（该格原物品会被替换掉）；选结构方块时结构名默认跟随本次模板名、预填加载模式和尺寸，进游戏拿出来放下就能加载。存档没有玩家记录时会跳过预置，导入照常，完成页会写明。
        4. 点「导入生成」，完成页选导出格式（网易加密版 / 解密 zip / 国际版 .mcworld，默认跟随导入格式）和写到哪里：默认另外导出（原存档不动，保存到应用文件区「导出」或文件 App，或分享）；从应用文件区打开的存档可直接注入写回原文件（二次确认，注入前自动备份 .bak、校验后原子替换、失败回滚，完成页可恢复备份），外部打开的存档只能另外导出。进游戏用结构方块填模板名加载整面墙（开了背包预置且成功时，背包里已经有预填好的结构方块）。

        文件浏览器：iOS 沙盒限制，只能浏览应用自己的文件区（应用文件区 / 导入的存档 / 导入的图片 / 导出 / 临时区），不能像电脑那样浏览整个设备；外部文件先经系统选择器导入一次，之后都在应用文件区里。

        注意：先在空地试加载确认朝向再正式放，生成位置错了会覆盖那里的方块，游戏里没有撤销；结构方块需要创造 / OP 才能拿。

        界面：iPhone 底部四页（项目/画布/属性/设置）模块化单栏，菜单收进各页右上「更多」；iPad 三栏，标题栏 — 收起左右面板、▢ 专注画布、✕ 清空项目，深浅色在设置页或「视图」菜单切换。拼图设置和命名会自动记住，关掉 App 重开还在（已选存档/图片要重新选，导入过的副本在应用文件区里）。

        图片带透明区域时，透明处导入后会变成黑色（地图画没有透明像素），预览里看到的就是最终效果。

        说明：为排查 iOS 26 启动闪退，当前版本暂未启用外接键盘快捷键与键盘「完成」栏；输入框可通过下滑页面收起键盘。
        """

    static func estimate(store: MapArtStore) -> String {
        let current = store.estimate >= 0
            ? "当前设置预计增量 +\(fmtBytes(store.estimate))\(store.backing == .none ? "" : "（含背板）")。"
            : "选好图片后这里会按当前设置算预计增量。"
        return """
        \(current)

        预计增量是导入后存档大约变大的体积，导入前先算体积账：块数越多越大；画质越低（4bit 省体积）每块越小；带背板会多一块结构体积；画面相同的地图块会去重复用，不重复占地方（见「工具 → 去重说明」）。

        这是估算，导入完成后的实际增量会显示在右面板和完成信息里，可以对照。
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
