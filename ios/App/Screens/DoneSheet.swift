import SwiftUI

// MARK: - 完成页（从零重写）
//
// 头部模板名+复制、警告卡、信息行（快照口径）、导出格式三选一
// （默认跟随导入格式）、写到哪里二选（默认另外导出；直接注入仅
// 应用文件区文件、二次确认+.bak 备份）、保存/分享/保存到文件 App、
// 恢复备份、内联反馈（成功绿字/错误红字/忙碌行，与根 alert 互斥）、
// 再导入一张。注入/恢复确认是 sheet 内单个 alert，不与根 alert 叠。

struct DoneSheet: View {
    @ObservedObject var store: MapArtStore
    let ink: Ink
    let actions: ScreenActions
    @Binding var sheet: InfoSheet?
    /// 二次确认：1 直接注入 2 恢复备份。
    @State private var confirmAction: Int?

    private var isInjectMode: Bool { store.writeMode == .inject }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    header
                    copyButton
                    warningCard
                    infoCard
                    exportCard
                    if isInjectMode { injectButton }
                    saveButton
                    shareButton
                    saveToFilesButton
                    if store.canInject && store.backupAvailable {
                        restoreButton
                    }
                    feedback
                    againButton
                    Text("用法：结构方块填模板名加载。另外导出默认名带「-地图画」，不会覆盖原存档；直接注入会先备份 .bak、校验后原子替换，失败自动回滚。")
                        .font(.footnote)
                        .foregroundStyle(ink.secondary)
                }
                .padding(20)
            }
            .background(ink.panel)
            .navigationTitle("导入完成")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("关闭") { sheet = nil }
                }
            }
            .alert(confirmAction == 2 ? "恢复备份？" : "直接注入到原存档？",
                   isPresented: Binding(
                       get: { confirmAction != nil },
                       set: { if !$0 { confirmAction = nil } })) {
                if confirmAction == 2 {
                    Button("恢复备份", role: .destructive) {
                        confirmAction = nil
                        store.restoreBackup()
                    }
                } else {
                    Button("直接注入", role: .destructive) {
                        confirmAction = nil
                        store.injectIntoSource()
                    }
                }
                Button("取消", role: .cancel) { confirmAction = nil }
            } message: {
                Text(confirmAction == 2
                     ? "用 .bak 备份覆盖「\(store.injectTargetName ?? "原存档")」"
                       + "当前内容？备份文件本身会保留。"
                     : "把\(store.exportFormat.exportLabel)新存档写回"
                       + "「\(store.injectTargetName ?? "原存档")」？"
                       + "注入前自动备份原文件为 .bak，校验后原子替换，"
                       + "失败自动回滚。")
            }
        }
        .screenSheetChrome(detents: [.large])
    }

    // MARK: 头部 / 警告 / 信息

    private var header: some View {
        VStack(spacing: 10) {
            Image(systemName: "checkmark.circle.fill")
                .font(.system(size: 56))
                .foregroundStyle(ink.accent)
            Text("地图画已写入")
                .font(.title2.weight(.bold))
            Text("模板名（进游戏填这个）")
                .font(.footnote)
                .foregroundStyle(ink.secondary)
            Text(store.result?.templateName ?? store.normalizedTemplateName)
                .font(.title.weight(.bold))
                .foregroundStyle(ink.accent)
                .multilineTextAlignment(.center)
                .lineLimit(3)
                .minimumScaleFactor(0.6)
        }
        .padding(20)
        .frame(maxWidth: .infinity)
        .background(ink.accentBg,
                    in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    private var copyButton: some View {
        Button { store.copyTemplateName() } label: {
            Label(store.copied ? "已复制模板名" : "复制模板名",
                  systemImage: store.copied ? "checkmark" : "doc.on.doc")
        }
        .buttonStyle(ProButtonStyle(background: ink.primary,
                                    foreground: .white,
                                    border: .clear,
                                    fillWidth: true))
    }

    private var warningCard: some View {
        VStack(alignment: .leading, spacing: 6) {
            Label("先在空地试加载确认朝向，再正式放。",
                  systemImage: "exclamationmark.triangle.fill")
                .font(.subheadline.weight(.semibold))
            Text("生成位置错了会覆盖那里的方块，游戏里没有撤销；结构方块需要创造 / OP 才能拿。")
                .font(.footnote)
        }
        .foregroundStyle(ink.amberText)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .background(ink.amberBg,
                    in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    private var infoCard: some View {
        VStack(spacing: 10) {
            infoRow("地图画",
                    "\(store.resultArtName) · \(store.resultGridW * store.resultGridH) 张"
                    + "（\(ScreenLabels.numberingRange(w: store.resultGridW, h: store.resultGridH))）")
            infoRow("背板", ScreenLabels.backing(store.resultBacking))
            if let result = store.result {
                infoRow("体积增量",
                        store.resultEstimate >= 0
                        ? "+\(fmtBytes(result.dbDeltaBytes))（预计 +\(fmtBytes(store.resultEstimate))）"
                        : "+\(fmtBytes(result.dbDeltaBytes))")
                infoRow("地图记录",
                        "新建 \(result.newMapCount) 条 · 复用 \(result.reusedMapCount) 条")
                if result.inventoryPreset.enabled {
                    infoRow("背包预置", result.inventoryPreset.summary)
                }
            } else {
                infoRow("体积增量", "—")
            }
            infoRow("导入格式", store.importFormat?.importLabel ?? "—")
            infoRow("输出文件", store.plannedOutputName)
        }
        .padding(16)
        .background(ink.field,
                    in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    private func infoRow(_ key: String, _ value: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text(key).foregroundStyle(ink.secondary)
            Spacer()
            Text(value).fontWeight(.medium)
                .multilineTextAlignment(.trailing)
        }
        .font(.subheadline)
    }

    // MARK: 导出格式 / 写到哪里

    private var exportCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            SegmentedRow(label: "导出格式",
                         selection: $store.exportFormat,
                         options: SaveFormat.allCases.map {
                             ($0, $0.shortLabel)
                         },
                         caption: "默认跟随导入格式",
                         unselectedBg: ink.panel)
            Text("\(store.exportFormat.exportLabel) · "
                 + "\(store.exportFormat.exportDetail)")
                .font(.caption)
                .foregroundStyle(ink.secondary)
            writeModeRow
        }
        .padding(16)
        .background(ink.field,
                    in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    /// 「写到哪里」：默认另外导出；直接注入只对应用文件区内文件可选，
    /// 外部文件置灰并说明只能另外导出。注入模式下保存钮降为次要样式。
    private var writeModeRow: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Text("写到哪里")
                    .font(.footnote)
                    .foregroundStyle(ink.secondary)
                Text("默认另外导出")
                    .font(.caption)
                    .foregroundStyle(ink.secondary)
                Spacer(minLength: 0)
            }
            HStack(spacing: 6) {
                modeButton("另外导出", mode: .exportCopy, enabled: true)
                modeButton("直接注入", mode: .inject, enabled: store.canInject)
                    .opacity(store.canInject ? 1 : 0.45)
            }
            .padding(4)
            .background(ink.field, in: Capsule())
            .overlay(Capsule().stroke(ink.border, lineWidth: 1))
            Text(store.canInject
                 ? "直接注入写回「\(store.injectTargetName ?? "原存档")」，"
                   + "注入前自动备份原文件为 .bak，临时校验后原子替换，"
                   + "失败自动回滚；注入需二次确认。"
                 : "这个存档是从外部打开的，拿不到原文件位置，只能另外导出；"
                   + "从应用文件区打开的存档才能直接注入。")
                .font(.caption)
                .foregroundStyle(ink.secondary)
        }
    }

    private func modeButton(_ title: String, mode: SaveWriteMode,
                            enabled: Bool) -> some View {
        Button {
            Haptics.selection()
            store.writeMode = mode
        } label: {
            Text(title)
                .font(.subheadline.weight(.semibold))
                .lineLimit(1)
                .frame(maxWidth: .infinity, minHeight: 44)
        }
        .buttonStyle(ProButtonStyle(
            background: store.writeMode == mode ? ink.primary : ink.panel,
            foreground: store.writeMode == mode ? .white : .primary,
            border: ink.border, horizontalPadding: 6))
        .disabled(!enabled)
        .accessibilityAddTraits(store.writeMode == mode ? .isSelected : [])
    }

    // MARK: 动作钮 / 内联反馈 / 再导入

    private var injectButton: some View {
        Button { confirmAction = 1 } label: {
            Label(store.injected ? "已直接注入（可再注入）" : "直接注入到原存档",
                  systemImage: "arrow.down.doc.fill")
        }
        .buttonStyle(ProButtonStyle(background: ink.primary,
                                    foreground: .white,
                                    border: .clear,
                                    fillWidth: true))
        .disabled(!store.canInject || store.busyMessage != nil
                  || store.result == nil)
    }

    private var saveButton: some View {
        Button { actions.saveCopy() } label: {
            Label(store.exportSaved ? "已保存新存档（可再保存）" : "保存新存档",
                  systemImage: "square.and.arrow.down")
        }
        .buttonStyle(ProButtonStyle(
            background: isInjectMode ? ink.toolbarBg : ink.primary,
            foreground: isInjectMode ? .primary : .white,
            border: isInjectMode ? ink.border : .clear,
            fillWidth: true))
        .disabled(store.result == nil || store.busyMessage != nil)
    }

    private var shareButton: some View {
        Button { actions.shareOutput() } label: {
            Label(store.shared ? "已分享新存档（可再分享）" : "分享新存档",
                  systemImage: "square.and.arrow.up")
        }
        .buttonStyle(ProButtonStyle(background: ink.toolbarBg,
                                    foreground: .primary,
                                    border: ink.border,
                                    fillWidth: true))
        .disabled(store.result == nil || store.busyMessage != nil)
    }

    private var saveToFilesButton: some View {
        Button { actions.saveCopyToFilesApp() } label: {
            Label("保存到文件 App", systemImage: "folder")
        }
        .buttonStyle(ProButtonStyle(background: ink.toolbarBg,
                                    foreground: .primary,
                                    border: ink.border,
                                    fillWidth: true))
        .disabled(store.result == nil || store.busyMessage != nil)
    }

    private var restoreButton: some View {
        Button { confirmAction = 2 } label: {
            Label("恢复备份（.bak）", systemImage: "arrow.counterclockwise")
        }
        .buttonStyle(ProButtonStyle(background: ink.toolbarBg,
                                    foreground: .primary,
                                    border: ink.border,
                                    fillWidth: true))
        .disabled(store.busyMessage != nil)
    }

    @ViewBuilder
    private var feedback: some View {
        if let message = store.exportMessage {
            Label(message, systemImage: "checkmark.circle.fill")
                .font(.footnote.weight(.medium))
                .foregroundStyle(ink.accent)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(12)
                .background(ink.accentBg,
                            in: RoundedRectangle(cornerRadius: 12,
                                                 style: .continuous))
        }
        if let exportError = store.exportError {
            Label(exportError, systemImage: "exclamationmark.triangle.fill")
                .font(.footnote.weight(.medium))
                .foregroundStyle(ink.danger)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(12)
                .background(ink.amberBg,
                            in: RoundedRectangle(cornerRadius: 12,
                                                 style: .continuous))
        }
        if let busy = store.busyMessage {
            HStack(spacing: 8) {
                ProgressView()
                Text(busy)
                    .font(.footnote)
                    .foregroundStyle(ink.secondary)
            }
        }
    }

    private var againButton: some View {
        Button("再导入一张（换图 / 改名后继续）") { sheet = nil }
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(ink.accent)
            .buttonStyle(.plain)
            .frame(maxWidth: .infinity, minHeight: 44)
    }
}
