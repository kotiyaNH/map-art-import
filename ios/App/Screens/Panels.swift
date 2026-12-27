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
            VStack(alignment: .leading, spacing: 14) {
                Text("项目")
                    .font(.system(.headline, design: .serif).weight(.semibold))
                    .foregroundStyle(ink.secondary)
                VStack(alignment: .leading, spacing: 2) {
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
                Text("图层 / 地图块")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(ink.secondary)
                TileGridView(store: store, ink: ink,
                             selectedCol: $selectedCol,
                             selectedRow: $selectedRow)
                Text("已选 \(selectedRow)-\(selectedCol)（行-列）· 第 \(selectedRow) 行第 \(selectedCol) 列")
                    .font(.caption)
                    .foregroundStyle(ink.secondary)
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .scrollDismissesKeyboard(.interactively)
        .background(ink.panel)
    }

    private func treeLabel(icon: String, text: String,
                           highlighted: Bool) -> some View {
        HStack(spacing: 7) {
            Image(systemName: icon)
                .font(.caption)
                .foregroundStyle(highlighted ? ink.accent : ink.secondary)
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
        .background(highlighted ? ink.accentBg : Color.clear,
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
                .foregroundStyle(ink.secondary)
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

    /// 图层格：W≤6 显示行-列字、W>10 间距 2/圆角 3，选中深橙白字。
    var body: some View {
        let gridSpacing: CGFloat = store.gridW > 10 ? 2 : 4
        let showText = store.gridW <= 6
        let corner: CGFloat = store.gridW > 10 ? 3 : 6
        let columns = Array(
            repeating: GridItem(.flexible(minimum: 8), spacing: gridSpacing),
            count: max(1, store.gridW))
        return LazyVGrid(columns: columns, spacing: gridSpacing) {
            ForEach(0..<(store.gridW * store.gridH), id: \.self) { index in
                let col = index % store.gridW + 1
                let row = index / store.gridW + 1
                let selected = col == selectedCol && row == selectedRow
                Button {
                    Haptics.selection()
                    withAnimation(.spring(response: 0.3, dampingFraction: 0.85)) {
                        selectedCol = col
                        selectedRow = row
                    }
                } label: {
                    Group {
                        if store.gridW <= 5 {
                            tileText(row: row, col: col, showText: showText,
                                     selected: selected, size: 10)
                                .frame(maxWidth: .infinity, minHeight: 44)
                        } else {
                            tileText(row: row, col: col, showText: showText,
                                     selected: selected, size: 9)
                                .frame(maxWidth: .infinity, maxHeight: .infinity)
                                .aspectRatio(1, contentMode: .fit)
                        }
                    }
                    .background(selected ? ink.primary
                                : ink.accent.opacity(
                                    0.16 + 0.07 * Double((col + row) % 3)),
                                in: RoundedRectangle(cornerRadius: corner,
                                                     style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: corner,
                                              style: .continuous)
                        .stroke(selected ? ink.accent : ink.border,
                                lineWidth: selected ? 2
                                    : (store.gridW > 10 ? 0.5 : 1)))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("地图块 \(row)-\(col)")
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
    }

    private func tileText(row: Int, col: Int, showText: Bool,
                          selected: Bool, size: CGFloat) -> some View {
        Text(showText ? "\(row)-\(col)" : "")
            .font(.system(size: size, weight: selected ? .bold : .regular))
            .lineLimit(1)
            .minimumScaleFactor(0.5)
            .foregroundStyle(selected ? Color.white : Color.primary)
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
                    .font(.system(.headline, design: .serif).weight(.semibold))
                    .foregroundStyle(ink.secondary)
                PropertyRow(ink: ink, label: "宽（块）") {
                    CompactStepper(value: $store.gridW, label: "宽")
                }
                // 只有宽有滑杆，高没有；与宽步进双向同步
                PropertyRow(ink: ink, label: "宽滑杆") {
                    Slider(value: Binding(
                        get: { Double(store.gridW) },
                        set: { store.gridW = Int($0.rounded()) }),
                           in: 1...16, step: 1)
                        .tint(ink.accent)
                        .frame(minHeight: 44)
                        .accessibilityLabel("宽滑杆")
                        .accessibilityValue("\(store.gridW) 块")
                }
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
                                      : store.estimate < 0 ? "计算中…"
                                      : "+\(fmtBytes(store.estimate))"
                                          + (store.backing == .none
                                             ? "" : "（含背板）"))
                }
                PropertyRow(ink: ink, label: "实际增量") {
                    ReadOnlyField(ink: ink,
                                  text: store.result.map {
                                      "+\(fmtBytes($0.dbDeltaBytes))"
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
                if let missing = missingHint {
                    Text(missing)
                        .font(.footnote.weight(.medium))
                        .foregroundStyle(ink.amberText)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(10)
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
                    .font(.caption)
                    .foregroundStyle(ink.secondary)
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .scrollDismissesKeyboard(.interactively)
        .background(ink.panel)
        .animation(.spring(response: 0.35, dampingFraction: 0.88),
                   value: store.adapt)
    }

    private var missingHint: String? {
        if store.busyMessage != nil { return nil }
        var missing: [String] = []
        if store.saveLabel == nil { missing.append("打开存档") }
        if store.sourceImage == nil { missing.append("选择图片") }
        if !missing.isEmpty {
            return "还差：" + missing.joined(separator: "、") + "，齐了就能导入生成。"
        }
        if store.rotating { return "正在旋转图片，等一下再导入。" }
        if !store.previewReady { return "预览计算中，算好就能导入生成。" }
        return nil
    }
}

/// 背包预置方块：总开关（默认关）、10 种方块 3 列胶囊、结构名
/// （默认跟随模板名）、数量 1–64、36 格点选（上 27 背包下 9 快捷栏）。
struct PresetSection: View {
    @ObservedObject var store: MapArtStore
    let ink: Ink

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
            HStack(alignment: .center, spacing: 10) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("背包预置方块")
                        .font(.subheadline.weight(.semibold))
                    Text("开启后导入时写入玩家背包，默认关")
                        .font(.caption)
                        .foregroundStyle(ink.secondary)
                }
                Spacer(minLength: 0)
                Toggle("背包预置方块", isOn: $store.presetEnabled)
                    .labelsHidden()
                    .frame(minWidth: 51, minHeight: 44)
                    .accessibilityLabel("背包预置方块开关")
            }
            if store.presetEnabled {
                enabledBody
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(ink.toolbarBg,
                    in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous)
            .stroke(ink.border, lineWidth: 1))
    }

    @ViewBuilder
    private var enabledBody: some View {
        Text("方块类型")
            .font(.footnote.weight(.semibold))
            .foregroundStyle(ink.secondary)
        VStack(spacing: 6) {
            ForEach(Array(blockRows.enumerated()), id: \.offset) { _, row in
                HStack(spacing: 6) {
                    ForEach(row, id: \.id) { block in
                        Button {
                            Haptics.selection()
                            store.presetBlockId = block.id
                        } label: {
                            Text(capsuleLabel(block))
                                .font(.footnote.weight(.semibold))
                                .lineLimit(1)
                                .minimumScaleFactor(0.75)
                                .frame(maxWidth: .infinity, minHeight: 44)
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
                            .frame(maxWidth: .infinity, minHeight: 44)
                    }
                }
            }
        }
        if store.presetBlockId == "minecraft:structure_block" {
            VStack(alignment: .leading, spacing: 6) {
                Text("结构名（默认填本次模板名）")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(ink.secondary)
                NameField(ink: ink, placeholder: "mapart:海报1",
                          text: structureBinding, noCapitalize: true)
                HStack(spacing: 10) {
                    Text("跟随模板名")
                        .font(.footnote)
                        .foregroundStyle(ink.secondary)
                    Spacer(minLength: 0)
                    Toggle("跟随模板名",
                           isOn: $store.presetStructureFollowsTemplate)
                        .labelsHidden()
                        .frame(minWidth: 51, minHeight: 44)
                        .accessibilityLabel("结构名跟随模板名开关")
                }
                if let nameError = store.presetStructureNameError {
                    Text(nameError)
                        .font(.caption)
                        .foregroundStyle(ink.danger)
                }
                Text("预填加载模式，尺寸 \(store.backing == .none ? 1 : 2)×\(store.gridH)×\(store.gridW)（厚×行×列，含背板时厚 2），放下就能加载整面墙。")
                    .font(.caption)
                    .foregroundStyle(ink.secondary)
            }
        }
        PropertyRow(ink: ink, label: "数量") {
            CompactStepper(value: $store.presetCount, label: "数量",
                       maxValue: 64, unit: "个")
        }
        VStack(alignment: .leading, spacing: 6) {
            Text("放进哪一格（点选，背包满也替换该格）")
                .font(.footnote.weight(.semibold))
                .foregroundStyle(ink.secondary)
            Text("上 27 格是背包，下 9 格是快捷栏；格子可左右滑动。")
                .font(.caption)
                .foregroundStyle(ink.secondary)
            presetSlotGrid
        }
        VStack(alignment: .leading, spacing: 4) {
            Text("\(MapArtEngine.InventoryPreset.slotLabel(store.presetSlot)) · 该格原物品会被替换掉")
                .font(.footnote.weight(.semibold))
            Text("生存模式需创造 / OP 才能使用这些方块。存档没有玩家记录时会跳过预置，导入照常。")
                .font(.caption)
        }
        .foregroundStyle(ink.amberText)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(10)
        .background(ink.amberBg,
                    in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    /// 36 格点选：每格 44×44 命中，9 列横向滚动不压小，
    /// 选中格深橙显方块一字简称，出现/变更自动滚到选中列。
    private var presetSlotGrid: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: true) {
                VStack(alignment: .leading, spacing: 6) {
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
        HStack(spacing: 6) {
            ForEach(slots, id: \.self) { slot in
                let selected = store.presetSlot == slot
                Button {
                    Haptics.selection()
                    store.presetSlot = slot
                } label: {
                    Text(selected
                         ? MapArtEngine.InventoryPreset.shortLabel(
                            for: store.presetBlockId)
                         : "\(slot)")
                        .font(selected ? .subheadline.weight(.bold) : .footnote)
                        .foregroundStyle(selected ? Color.white : ink.secondary)
                        .frame(width: 44, height: 44)
                        .background(selected ? ink.primary : ink.field,
                                    in: RoundedRectangle(cornerRadius: 10,
                                                         style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 10,
                                                  style: .continuous)
                            .stroke(ink.border, lineWidth: 1))
                        .contentShape(RoundedRectangle(cornerRadius: 10,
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
