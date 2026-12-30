import SwiftUI

// MARK: - 左面板（项目树 + 图层格）/ 右面板（全部属性）从零重写

/// 左面板：存档/图片行、拼图与命名只读树、W×H 地图块图层格点选。
struct ProjectPanel: View {
    @ObservedObject var store: MapArtStore
    let ink: Ink
    let actions: ScreenActions
    @Binding var selectedCol: Int
    @Binding var selectedRow: Int

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Text("项目")
                    .font(.system(size: UiSize.title, design: .serif).weight(.semibold))
                    .foregroundStyle(ink.secondary)
                VStack(alignment: .leading, spacing: 4) {
                    treeRow(icon: "archivebox",
                            text: store.saveLabel.map {
                                "存档  \(ScreenLabels.splitLabel($0, specCount: 3).name)"
                            } ?? "存档  未选择",
                            highlighted: store.saveLabel != nil) {
                        actions.openSave()
                    }
                    if let label = store.saveLabel {
                        treeChild(ScreenLabels.splitLabel(label, specCount: 3).spec)
                    }
                    Menu {
                        ImageSourceMenuItems(actions: actions)
                    } label: {
                        treeLabel(icon: "photo",
                                  text: store.imageLabel.map {
                                      "图片  \(ScreenLabels.splitLabel($0, specCount: 1).name)"
                                  } ?? "图片  未选择",
                                  highlighted: store.sourceImage != nil)
                    }
                    if let label = store.imageLabel {
                        treeChild(ScreenLabels.splitLabel(label, specCount: 1).spec)
                    }
                    treeGroupTitle("拼图设置")
                    treeChild("尺寸  \(store.gridW) × \(store.gridH)")
                    treeChild("画质  \(ScreenLabels.quant(store.quantBits))")
                    treeChild("适配  \(ScreenLabels.adapt(store.adapt))"
                              + (store.adapt == .fit
                                 ? " · 边色\(ScreenLabels.border(store.borderChoice))" : ""))
                    treeChild("背板  \(ScreenLabels.backing(store.backing))")
                    treeChild(store.presetEnabled
                              ? "背包预置  \(MapArtEngine.InventoryPreset.label(for: store.presetBlockId)) · \(MapArtEngine.InventoryPreset.slotLabel(store.presetSlot)) ×\(store.presetCount)"
                              : "背包预置  关")
                    treeGroupTitle("命名")
                    treeChild("模板  \(store.normalizedTemplateName)")
                    treeChild("画名  \(store.effectiveArtName) \(ScreenLabels.numberingRange(w: store.gridW, h: store.gridH))")
                }
                Divider().overlay(ink.border)
                BatchQueuePanel(store: store, ink: ink,
                                actions: actions)
                Divider().overlay(ink.border)
                Text("图层 / 地图块")
                    .font(.system(size: UiSize.small).weight(.semibold))
                    .foregroundStyle(ink.secondary)
                TileGridView(store: store, ink: ink,
                             selectedCol: $selectedCol,
                             selectedRow: $selectedRow)
                Text("已选 \(selectedRow)-\(selectedCol)（行-列）· 第 \(selectedRow) 行第 \(selectedCol) 列")
                    .font(.system(size: UiSize.small))
                    .foregroundStyle(ink.secondary)
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .scrollDismissesKeyboard(.interactively)
        .background(ink.panel)
    }

    private func treeLabel(icon: String, text: String,
                           highlighted: Bool) -> some View {
        HStack(spacing: 8) {
            Image(systemName: icon)
                .font(.system(size: UiSize.small))
                .foregroundStyle(highlighted ? ink.accent : ink.secondary)
                .frame(width: 16)
            Text(text)
                .font(.system(size: UiSize.small).weight(highlighted ? .semibold : .regular))
                .foregroundStyle(ink.text)
                .lineLimit(1)
                .truncationMode(.middle)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 8)
        .frame(minHeight: UiSize.button)
        .background(highlighted ? ink.accentBg : Color.clear,
                    in: RoundedRectangle(cornerRadius: 12, style: .continuous))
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
        HStack(spacing: 8) {
            Image(systemName: "folder")
                .font(.system(size: UiSize.small))
                .foregroundStyle(ink.secondary)
                .frame(width: 16)
            Text(text).font(.system(size: UiSize.small))
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 8)
        .frame(minHeight: 32)
    }

    private func treeChild(_ text: String) -> some View {
        Text(text)
            .font(.system(size: UiSize.small))
            .foregroundStyle(ink.secondary)
            .lineLimit(1)
            .truncationMode(.middle)
            .padding(.leading, 31)
            .frame(maxWidth: .infinity, minHeight: 26, alignment: .leading)
    }

}


/// 图层格模块：W×H 地图块点选（左面板与手机项目页共用）。
struct TileGridView: View {
    @ObservedObject var store: MapArtStore
    let ink: Ink
    @Binding var selectedCol: Int
    @Binding var selectedRow: Int
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// 图层格：每格 48×48pt 横向滑动不压小，选中自动滚入；
    /// W>6 格内只显列号，完整行-列在格下方与无障碍标签里。
    var body: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: true) {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(1...max(1, store.gridH), id: \.self) { row in
                        HStack(spacing: 8) {
                            ForEach(1...max(1, store.gridW), id: \.self) { col in
                                tile(row: row, col: col)
                            }
                        }
                    }
                }
                .padding(.vertical, 4)
            }
            .onChange(of: selectedCol) { _, _ in
                withAnimation { proxy.scrollTo("\(selectedRow)-\(selectedCol)",
                                               anchor: .center) }
            }
            .onChange(of: selectedRow) { _, _ in
                withAnimation { proxy.scrollTo("\(selectedRow)-\(selectedCol)",
                                               anchor: .center) }
            }
        }
    }

    private func tile(row: Int, col: Int) -> some View {
        let selected = col == selectedCol && row == selectedRow
        return Button {
            Haptics.selection()
            withAnimation(reduceMotion ? nil
                          : .spring(response: 0.3,
                                    dampingFraction: 0.85)) {
                selectedCol = col
                selectedRow = row
            }
        } label: {
            Text(store.gridW > 6 ? "\(col)" : "\(row)-\(col)")
                .font(.system(size: 13,
                              weight: selected ? .bold : .regular))
                .lineLimit(1)
                .foregroundStyle(selected ? Color.white : ink.text)
                .frame(width: 48, height: 48)
                .background(selected ? ink.primary
                            : ink.accent.opacity(
                                0.16 + 0.07 * Double((col + row) % 3)),
                            in: RoundedRectangle(cornerRadius: 12,
                                                 style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 12,
                                          style: .continuous)
                    .stroke(selected ? ink.accent : ink.border,
                            lineWidth: selected ? 2 : 1))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .id("\(row)-\(col)")
        .accessibilityLabel("地图块 行 \(row) 列 \(col)")
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func tileText(row: Int, col: Int, showText: Bool,
                          selected: Bool, size: CGFloat) -> some View {
        Text(showText ? "\(row)-\(col)" : "")
            .font(.system(size: size, weight: selected ? .bold : .regular))
            .lineLimit(1)
            .minimumScaleFactor(0.5)
            .foregroundStyle(selected ? Color.white : ink.text)
    }
}

/// 右面板：宽高步进+宽滑杆、画质/适配/边色/背板、双命名、背包预置
/// （10 方块/36 格/数量）、预计与实际增量、缺项提示、导入/保存/完成钮。
struct PropertyPanel: View {
    @ObservedObject var store: MapArtStore
    let ink: Ink
    let actions: ScreenActions

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                Text("属性")
                    .font(.system(size: UiSize.title, design: .serif).weight(.semibold))
                    .foregroundStyle(ink.secondary)
                PropertyRow(ink: ink, label: "宽（块）") {
                    CompactStepper(value: $store.gridW, label: "宽")
                }
                // 宽滑杆整宽一行（不重复标题），与宽步进双向同步
                Slider(value: Binding(
                        get: { Double(store.gridW) },
                        set: { store.gridW = Int($0.rounded()) }),
                           in: 1...16, step: 1)
                        .tint(ink.accent)
                        .frame(minHeight: UiSize.button)
                        .accessibilityLabel("宽滑杆")
                    .accessibilityValue("\(store.gridW) 块")
                PropertyRow(ink: ink, label: "高（块）") {
                    CompactStepper(value: $store.gridH, label: "高")
                }
                SegmentedRow(label: "画质",
                             selection: $store.quantBits,
                             options: [(8, "原图"), (5, "均衡"), (4, "省体积")],
                             caption: ScreenLabels.quant(store.quantBits))
                SegmentedRow(label: "适配",
                             selection: $store.adapt,
                             options: [(AdaptMode.crop, "裁剪"),
                                       (AdaptMode.fit, "留边"),
                                       (AdaptMode.stretch, "拉伸")])
                if store.adapt == .fit {
                    SegmentedRow(label: "边色",
                                 selection: $store.borderChoice,
                                 options: [(0, "平均色"), (1, "黑"), (2, "白")])
                }
                SegmentedRow(label: "背板",
                             selection: $store.backing,
                             options: [(MapArtEngine.Backing.smoothStone, "平滑石头"),
                                       (MapArtEngine.Backing.quartz, "石英块"),
                                       (MapArtEngine.Backing.none, "无")])
                PuzzlePresetSection(store: store, ink: ink)
                PropertyRow(ink: ink, label: "模板名") {
                    NameField(ink: ink, placeholder: "mapart:海报1",
                              text: $store.templateName, noCapitalize: true)
                }
                if let nameError = store.templateNameError {
                    PanelNote(ink: ink, text: nameError, color: ink.danger)
                } else if store.pendingMatches {
                    PanelNote(ink: ink, text: "已写入存档副本，再点导入只重新打包",
                              color: ink.secondary)
                } else if store.templateNameTaken {
                    PanelNote(ink: ink, text: "存档里已有同名模板，换个名字",
                              color: ink.danger)
                }
                PropertyRow(ink: ink, label: "地图画名") {
                    NameField(ink: ink, placeholder: "海报1",
                              text: $store.artName)
                }
                PanelNote(ink: ink,
                          text: "每张自动编号 \(ScreenLabels.numberingRange(w: store.gridW, h: store.gridH))（行-列）",
                          color: ink.secondary)
                if let nameError = store.artNameError {
                    PanelNote(ink: ink, text: nameError, color: ink.danger)
                }
                PresetSection(store: store, ink: ink)
                PropertyRow(ink: ink, label: "预计增量") {
                    ReadOnlyField(ink: ink,
                                  text: store.sourceImage == nil ? "—"
                                      : store.estimate == -1 ? "计算中…"
                                      : fmtSignedBytes(store.estimate)
                                          + (store.backing == .none
                                             ? "" : "（含背板）"))
                }
                PropertyRow(ink: ink, label: "上次实际增量") {
                    ReadOnlyField(ink: ink,
                                  text: store.result.map {
                                      fmtSignedBytes($0.dbDeltaBytes)
                                  } ?? "—")
                }
                if let result = store.result {
                    PanelNote(ink: ink,
                              text: "地图记录：新建 \(result.newMapCount) 条 · 复用 \(result.reusedMapCount) 条",
                              color: ink.secondary)
                    if result.inventoryPreset.enabled {
                        PanelNote(ink: ink,
                                  text: "背包预置：\(result.inventoryPreset.summary)",
                                  color: result.inventoryPreset.applied
                                      ? ink.secondary : ink.amberText)
                    }
                }
                if let missing = store.importHint {
                    Text(missing)
                        .font(.system(size: UiSize.small).weight(.medium))
                        .foregroundStyle(ink.amberText)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(12)
                        .background(ink.amberBg,
                                    in: RoundedRectangle(cornerRadius: 12,
                                                         style: .continuous))
                }
                Button { store.doImport() } label: {
                    Label("导入生成", systemImage: "square.grid.3x3.fill")
                }
                .buttonStyle(ProButtonStyle(background: ink.primary,
                                            foreground: .white,
                                            border: .clear,
                                            fillWidth: true))
                .disabled(!store.canImport)
                if !store.batchQueue.isEmpty
                    || store.hasBatchPendingPack {
                    if store.hasBatchPendingPack {
                        Button { store.repackBatch() } label: {
                            Label("重新打包（批量）",
                                  systemImage: "shippingbox")
                        }
                        .buttonStyle(ProButtonStyle(
                            background: ink.primary, foreground: .white,
                            border: .clear, fillWidth: true))
                        .disabled(store.busyMessage != nil)
                    }
                    Button { store.doBatchImport() } label: {
                        Label("批量导入生成（\(store.batchQueue.count) 张）",
                              systemImage: "photo.on.rectangle.angled")
                    }
                    .buttonStyle(ProButtonStyle(
                        background: ink.toolbarBg, foreground: .primary,
                        border: ink.border, fillWidth: true))
                    .disabled(!store.canBatchImport)
                }
                Button { actions.saveCopy() } label: {
                    Label(store.exportSaved ? "已保存副本（可再保存）" : "保存副本",
                          systemImage: "square.and.arrow.down")
                }
                .buttonStyle(ProButtonStyle(background: ink.toolbarBg,
                                            foreground: .primary,
                                            border: ink.border,
                                            fillWidth: true))
                .disabled(store.result == nil || store.busyMessage != nil)
                if store.result != nil {
                    Button { actions.showDone() } label: {
                        Label("查看完成信息", systemImage: "checkmark.circle")
                    }
                    .buttonStyle(ProButtonStyle(background: ink.toolbarBg,
                                                foreground: .primary,
                                                border: ink.border,
                                                fillWidth: true))
                }
                Text("导入只写存档副本。完成页可选导出格式（网易加密 / 解密 zip / .mcworld，默认跟随导入格式）；默认另外导出、原存档不动，应用文件区的存档也可直接注入（先备份 .bak）。")
                    .font(.system(size: UiSize.small))
                    .foregroundStyle(ink.secondary)
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            // 忙碌时设置控件禁用，处理中途不改拼图参数。
            .disabled(store.busyMessage != nil)
        }
        .scrollDismissesKeyboard(.interactively)
        .background(ink.panel)
        .animation(.spring(response: 0.35, dampingFraction: 0.88),
                   value: store.adapt)
    }

}

/// 背包预置方块：总开关（默认关）、10 种方块 3 列胶囊、结构名
/// （默认跟随模板名）、数量 1–64、36 格点选（上 27 背包下 9 快捷栏）。
struct PresetSection: View {
    @ObservedObject var store: MapArtStore
    let ink: Ink
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// 胶囊短名：连锁/循环去掉「方块」才不截断。
    private func capsuleLabel(
        _ block: MapArtEngine.InventoryPreset.HiddenBlock) -> String {
        switch block.id {
        case "minecraft:chain_command_block": return "连锁命令"
        case "minecraft:repeating_command_block": return "循环命令"
        default: return block.label
        }
    }

    private var blockRows: [[MapArtEngine.InventoryPreset.HiddenBlock]] {
        let blocks = MapArtEngine.InventoryPreset.hiddenBlocks
        return stride(from: 0, to: blocks.count, by: 3).map {
            Array(blocks[$0..<min($0 + 3, blocks.count)])
        }
    }

    /// 结构名输入绑定：跟随时显示本次模板名，手改即切不跟随。
    private var structureBinding: Binding<String> {
        Binding(
            get: { store.effectivePresetStructureName },
            set: { newValue in
                store.presetStructureFollowsTemplate = false
                store.presetStructureName = String(newValue.prefix(256))
            })
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .center, spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("背包预置方块（可选）")
                        .font(.system(size: UiSize.body).weight(.semibold))
                    Text("开启后导入时写入玩家背包，默认关")
                        .font(.system(size: UiSize.small))
                        .foregroundStyle(ink.secondary)
                }
                Spacer(minLength: 0)
                Toggle("背包预置方块", isOn: $store.presetEnabled)
                    .labelsHidden()
                    .frame(minWidth: 51, minHeight: UiSize.button)
                    .accessibilityLabel("背包预置方块开关")
            }
            if store.presetEnabled {
                enabledBody
            }
        }
        // 预置区去卡面：不再套一层底+描边，与面板同面。
        .frame(maxWidth: .infinity, alignment: .leading)
        .animation(reduceMotion ? nil
                   : .spring(response: 0.35, dampingFraction: 0.88),
                   value: store.presetEnabled)
    }

    @ViewBuilder
    private var enabledBody: some View {
        Text("方块类型")
            .font(.system(size: UiSize.small).weight(.semibold))
            .foregroundStyle(ink.secondary)
        VStack(spacing: 8) {
            ForEach(Array(blockRows.enumerated()), id: \.offset) { _, row in
                HStack(spacing: 8) {
                    ForEach(row, id: \.id) { block in
                        Button {
                            Haptics.selection()
                            store.presetBlockId = block.id
                        } label: {
                            Text(capsuleLabel(block))
                                .font(.system(size: UiSize.small).weight(.semibold))
                                .lineLimit(1)
                                .minimumScaleFactor(0.75)
                                .frame(maxWidth: .infinity, minHeight: UiSize.button)
                        }
                        .buttonStyle(ProButtonStyle(
                            background: store.presetBlockId == block.id
                                ? ink.primary : ink.field,
                            foreground: store.presetBlockId == block.id
                                ? .white : .primary,
                            border: ink.border, horizontalPadding: 4))
                        .accessibilityLabel("\(block.label)（\(block.id)）")
                        .accessibilityAddTraits(store.presetBlockId == block.id
                                               ? .isSelected : [])
                    }
                    ForEach(0..<(3 - row.count), id: \.self) { _ in
                        Color.clear
                            .frame(maxWidth: .infinity, minHeight: UiSize.button)
                    }
                }
            }
        }
        if store.presetBlockId == "minecraft:structure_block" {
            VStack(alignment: .leading, spacing: 8) {
                Text("结构名（默认填本次模板名）")
                    .font(.system(size: UiSize.small).weight(.semibold))
                    .foregroundStyle(ink.secondary)
                NameField(ink: ink, placeholder: "mapart:海报1",
                          text: structureBinding, noCapitalize: true)
                HStack(spacing: 12) {
                    Text("跟随模板名")
                        .font(.system(size: UiSize.small))
                        .foregroundStyle(ink.secondary)
                    Spacer(minLength: 0)
                    Toggle("跟随模板名",
                           isOn: $store.presetStructureFollowsTemplate)
                        .labelsHidden()
                        .frame(minWidth: 51, minHeight: UiSize.button)
                        .accessibilityLabel("结构名跟随模板名开关")
                }
                if let nameError = store.presetStructureNameError {
                    Text(nameError)
                        .font(.system(size: UiSize.small))
                        .foregroundStyle(ink.danger)
                }
                Text("预填加载模式，尺寸 \(store.backing == .none ? 1 : 2)×\(store.gridH)×\(store.gridW)（厚×行×列，含背板时厚 2），放下就能加载整面墙。")
                    .font(.system(size: UiSize.small))
                    .foregroundStyle(ink.secondary)
            }
        }
        PropertyRow(ink: ink, label: "数量") {
            CompactStepper(value: $store.presetCount, label: "数量",
                       maxValue: 64, unit: "个")
        }
        VStack(alignment: .leading, spacing: 8) {
            Text("放进哪一格（点选，背包满也替换该格）")
                .font(.system(size: UiSize.small).weight(.semibold))
                .foregroundStyle(ink.secondary)
            Text("上三行是背包 1–27，下行是快捷栏 1–9；格子可左右滑动。")
                .font(.system(size: UiSize.small))
                .foregroundStyle(ink.secondary)
            presetSlotGrid
        }
        VStack(alignment: .leading, spacing: 4) {
            Text("\(MapArtEngine.InventoryPreset.slotLabel(store.presetSlot)) · 该格原物品会被替换掉")
                .font(.system(size: UiSize.small).weight(.semibold))
            Text("生存模式需创造 / OP 才能使用这些方块。存档没有玩家记录时会跳过预置，导入照常。")
                .font(.system(size: UiSize.small))
        }
        .foregroundStyle(ink.amberText)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(ink.amberBg,
                    in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    /// 36 格点选：每格 48×48 命中，9 列横向滚动不压小，
    /// 选中格深橙显方块一字简称，出现/变更自动滚到选中列。
    private var presetSlotGrid: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: true) {
                VStack(alignment: .leading, spacing: 8) {
                    slotRow(Array(9..<18))
                    slotRow(Array(18..<27))
                    slotRow(Array(27..<36))
                    Divider().overlay(ink.border)
                    slotRow(Array(0..<9))
                }
                .padding(.vertical, 2)
                .padding(.bottom, 4)
            }
            .onAppear { scrollToSlot(store.presetSlot, proxy: proxy) }
            .onChange(of: store.presetSlot) { _, slot in
                scrollToSlot(slot, proxy: proxy)
            }
        }
    }

    private func scrollToSlot(_ slot: Int, proxy: ScrollViewProxy) {
        let col = slot % 9
        let anchor: UnitPoint = col <= 2 ? .leading
            : (col >= 6 ? .trailing : .center)
        proxy.scrollTo(slot, anchor: anchor)
    }

    private func slotRow(_ slots: [Int]) -> some View {
        HStack(spacing: 8) {
            ForEach(slots, id: \.self) { slot in
                let selected = store.presetSlot == slot
                Button {
                    Haptics.selection()
                    store.presetSlot = slot
                } label: {
                    Text(selected
                         ? MapArtEngine.InventoryPreset.shortLabel(
                            for: store.presetBlockId)
                         : "\(slot < 9 ? slot + 1 : slot - 8)")
                        .font(selected ? .subheadline.weight(.bold) : .footnote)
                        .foregroundStyle(selected ? Color.white : ink.secondary)
                        .frame(width: 48, height: 48)
                        .background(selected ? ink.primary : ink.field,
                                    in: RoundedRectangle(cornerRadius: 12,
                                                         style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 12,
                                                  style: .continuous)
                            .stroke(ink.border, lineWidth: 1))
                        .contentShape(RoundedRectangle(cornerRadius: 12,
                                                       style: .continuous))
                }
                .buttonStyle(.plain)
                .id(slot)
                .accessibilityLabel(
                    MapArtEngine.InventoryPreset.slotLabel(slot))
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
    }
}


/// 拼图预设收藏（iPad 属性面板与手机属性页共用）：
/// 收藏当前宽高/画质/适配/边色/背板，上限 8、去重（store 层），
/// 点条目套用（尺寸算手动），垃圾桶删除；重置设置不删收藏。
struct PuzzlePresetSection: View {
    @ObservedObject var store: MapArtStore
    let ink: Ink
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private func summary(_ preset: PuzzlePreset) -> String {
        let adapt = AdaptMode(rawValue: preset.adaptRaw) ?? .crop
        let backing: MapArtEngine.Backing = preset.backingIndex == 1
            ? .quartz : (preset.backingIndex == 2 ? .none : .smoothStone)
        var text = "\(preset.gridW)×\(preset.gridH) · "
            + ScreenLabels.quant(preset.quantBits)
            + " · " + ScreenLabels.adapt(adapt)
        if adapt == .fit {
            text += " · 边色" + ScreenLabels.border(preset.borderChoice)
        }
        text += " · 背板" + ScreenLabels.backing(backing)
        return text
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Text("拼图预设收藏")
                    .font(.system(size: UiSize.small).weight(.semibold))
                    .foregroundStyle(ink.secondary)
                Spacer(minLength: 0)
                Button {
                    store.addCurrentPuzzlePreset()
                } label: {
                    Label("收藏当前", systemImage: "star")
                        .font(.system(size: UiSize.small).weight(.semibold))
                        .frame(minWidth: 48, minHeight: 48)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .foregroundStyle(ink.accent)
                .disabled(store.busyMessage != nil)
                .accessibilityLabel("收藏当前拼图设置")
            }
            if store.puzzlePresets.isEmpty {
                Text("还没收藏。调好宽高画质后点「收藏当前」，下次一键套用（最多 8 个）。")
                    .font(.system(size: UiSize.small))
                    .foregroundStyle(ink.secondary)
            } else {
                ForEach(store.puzzlePresets) { preset in
                    HStack(spacing: 8) {
                        Button {
                            Haptics.selection()
                            store.applyPuzzlePreset(preset)
                        } label: {
                            Text(summary(preset))
                                .font(.system(size: UiSize.small))
                                .foregroundStyle(ink.text)
                                .lineLimit(1)
                                .minimumScaleFactor(0.8)
                                .frame(maxWidth: .infinity, minHeight: 48,
                                       alignment: .leading)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .disabled(store.busyMessage != nil)
                        .accessibilityLabel("套用预设 \(summary(preset))")
                        Button(role: .destructive) {
                            store.deletePuzzlePreset(preset)
                        } label: {
                            Image(systemName: "trash")
                                .frame(width: 48, height: 48)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .disabled(store.busyMessage != nil)
                        .accessibilityLabel("删除这个预设收藏")
                    }
                    .padding(.horizontal, 12)
                    .background(ink.field,
                                in: RoundedRectangle(cornerRadius: 12,
                                                     style: .continuous))
                }
            }
        }
        .animation(reduceMotion ? nil
                   : .spring(response: 0.35, dampingFraction: 0.88),
                   value: store.puzzlePresets.count)
    }
}
