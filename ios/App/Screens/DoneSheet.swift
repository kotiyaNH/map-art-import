import SwiftUI

// MARK: - 完成页（从零重写）
//
// 头部模板名+复制、警告卡、信息行（快照口径）、导出格式三选一
// （默认跟随导入格式）、写到哪里二选（默认另外导出；直接注入仅
// 应用文件区文件、二次确认+.bak 备份）、保存/分享/保存到文件 App、
// 恢复备份、内联反馈（成功橙字/错误红字/忙碌行，与根 alert 互斥）、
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
                    // 忙碌行顶部可见：打包/注入中不用滚到底才知道。
                    busyRow
                    header
                    copyButton
                    copyUsageButton
                    warningCard
                    infoCard
                    if let summary = store.batchSummary {
                        batchCard(summary)
                    }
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
                    Text("用法：结构方块填模板名加载。另外导出默认名以画名为基底带「-地图画」，不会覆盖原存档；直接注入会先备份 .bak、校验后原子替换，失败自动回滚。")
                        .font(.system(size: UiSize.small))
                        .foregroundStyle(ink.secondary)
                }
                .padding(24)
            }
            .background(ink.panel)
            .navigationTitle("导入完成")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("关闭") { sheet = nil }
                        .frame(minWidth: 48, minHeight: 48)
                        .disabled(store.busyMessage != nil)
                }
            }
            .alert(confirmAction == 2 ? "恢复备份？" : "直接注入到原存档？",
                   isPresented: Binding(
                       get: { confirmAction != nil },
                       set: { if !$0 { confirmAction = nil } })) {
                Button("取消", role: .cancel) { confirmAction = nil }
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
            } message: {
                Text(confirmAction == 2
                     ? "用注入前自动备份的 .bak 文件覆盖"
                       + "「\(store.injectTargetName ?? "原存档")」当前内容？"
                       + "现在这份内容会被覆盖掉，备份文件本身会保留。"
                     : "把\(store.exportFormat.exportLabel)新存档写回"
                       + "「\(store.injectTargetName ?? "原存档")」？"
                       + "注入前自动备份原文件为 .bak，校验后原子替换，"
                       + "失败自动回滚。"
                       + (store.backupAvailable
                          ? "注意：已有一份 .bak 备份，这次注入会把它替换成现在的原文件。"
                          : ""))
            }
        }
        .screenSheetChrome(detents: [.large])
        // 忙碌中禁下滑关完成页，免得打包/注入中途丢反馈。
        .interactiveDismissDisabled(store.busyMessage != nil)
    }

    @ViewBuilder
    private var busyRow: some View {
        if let busy = store.busyMessage {
            HStack(spacing: 8) {
                ProgressView()
                Text(busy)
                    .font(.system(size: UiSize.small).weight(.medium))
                    .foregroundStyle(ink.secondary)
                Spacer(minLength: 0)
                if store.busyCancellable {
                    Button("取消") { store.cancelBusy() }
                        .font(.system(size: UiSize.small).weight(.semibold))
                        .frame(minWidth: 48, minHeight: 48)
                }
            }
            .padding(.horizontal, 12)
            .background(ink.accentBg,
                        in: RoundedRectangle(cornerRadius: 12,
                                             style: .continuous))
        }
    }

    private var copyUsageButton: some View {
        Button { store.copyUsageInstructions() } label: {
            Label(store.copiedUsage ? "已复制使用说明" : "复制使用说明",
                  systemImage: store.copiedUsage ? "checkmark"
                                                 : "doc.text")
        }
        .buttonStyle(ProButtonStyle(background: ink.toolbarBg,
                                    foreground: .primary,
                                    border: ink.border,
                                    fillWidth: true))
        .disabled(store.busyMessage != nil)
    }

    /// 状态行：格式 · 保存态 · 注入态，即时跟随标记刷新。
    private var statusLine: String {
        let saved = store.exportSaved ? "已保存副本" : "未保存副本"
        let injectState = store.restoredBackup ? "已恢复备份"
            : (store.injected ? "已注入" : "未注入")
        return "\(store.exportFormat.exportLabel) · \(saved) · \(injectState)"
    }

    // MARK: 头部 / 警告 / 信息

    private var header: some View {
        VStack(spacing: 12) {
            Image(systemName: "checkmark.circle.fill")
                .font(.system(size: 56))
                .foregroundStyle(ink.accent)
            Text(store.injected ? "已直接注入原存档" : "新存档已生成")
                .font(.system(size: UiSize.title).weight(.bold))
            Text(store.injected
                 ? "生成的新存档已经写回原存档（有 .bak 备份可恢复）"
                 : "只是生成了新存档：还没保存到别处，也没注入原存档")
                .font(.system(size: UiSize.small))
                .foregroundStyle(ink.secondary)
                .multilineTextAlignment(.center)
            Text(statusLine)
                .font(.system(size: UiSize.small).weight(.medium))
                .foregroundStyle(ink.accent)
                .multilineTextAlignment(.center)
            if let summary = store.batchSummary {
                Text("批量结果：成功 \(summary.successCount) · 失败 \(summary.failureCount)")
                    .font(.system(size: UiSize.body).weight(.semibold))
                    .multilineTextAlignment(.center)
                Text("模板名（进游戏填这些）")
                    .font(.system(size: UiSize.small))
                    .foregroundStyle(ink.secondary)
                Text(summary.successEntries
                    .compactMap(\.templateName)
                    .joined(separator: "\n"))
                    .font(.system(size: UiSize.body).weight(.bold))
                    .foregroundStyle(ink.accent)
                    .multilineTextAlignment(.center)
            } else {
                Text("模板名（进游戏填这个）")
                    .font(.system(size: UiSize.small))
                    .foregroundStyle(ink.secondary)
                Text(store.result?.templateName ?? store.normalizedTemplateName)
                    .font(.system(size: UiSize.title).weight(.bold))
                    .foregroundStyle(ink.accent)
                    .multilineTextAlignment(.center)
                    .lineLimit(3)
                    .minimumScaleFactor(0.6)
            }
        }
        .padding(24)
        .frame(maxWidth: .infinity)
        .background(ink.accentBg,
                    in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    private var copyButton: some View {
        Button { store.copyTemplateName() } label: {
            Label(store.copied
                  ? (store.batchSummary != nil
                     ? "已复制全部模板名" : "已复制模板名")
                  : (store.batchSummary != nil
                     ? "复制全部模板名" : "复制模板名"),
                  systemImage: store.copied ? "checkmark" : "doc.on.doc")
        }
        .buttonStyle(ProButtonStyle(background: ink.toolbarBg,
                                    foreground: .primary,
                                    border: ink.border,
                                    fillWidth: true))
        .disabled(store.busyMessage != nil)
    }

    private var warningCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("先在空地试加载确认朝向，再正式放。",
                  systemImage: "exclamationmark.triangle.fill")
                .font(.system(size: UiSize.body).weight(.semibold))
            Text("生成位置错了会覆盖那里的方块，游戏里没有撤销；结构方块需要创造 / OP 才能拿。")
                .font(.system(size: UiSize.small))
        }
        .foregroundStyle(ink.amberText)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
        .background(ink.amberBg,
                    in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    private var infoCard: some View {
        VStack(spacing: 12) {
            if let summary = store.batchSummary {
                infoRow("地图画",
                        "批量成功 \(summary.successCount) 张 · 每张 "
                        + "\(store.resultGridW)×\(store.resultGridH) 块"
                        + "（\(ScreenLabels.numberingRange(w: store.resultGridW, h: store.resultGridH))）")
            } else {
                infoRow("地图画",
                        "\(store.resultArtName) · \(store.resultGridW * store.resultGridH) 张"
                        + "（\(ScreenLabels.numberingRange(w: store.resultGridW, h: store.resultGridH))）")
            }
            infoRow("背板", ScreenLabels.backing(store.resultBacking))
            if let result = store.result {
                infoRow("上次实际增量",
                        store.resultEstimate >= 0
                        ? "\(fmtSignedBytes(result.dbDeltaBytes))（预计 \(fmtSignedBytes(store.resultEstimate))）"
                        : fmtSignedBytes(result.dbDeltaBytes))
                infoRow("地图记录",
                        "新建 \(result.newMapCount) 条 · 复用 \(result.reusedMapCount) 条")
                if result.inventoryPreset.enabled {
                    infoRow("背包预置", result.inventoryPreset.summary)
                }
            } else {
                infoRow("上次实际增量", "—")
            }
            infoRow("导入格式", store.importFormat?.importLabel ?? "—")
            infoRow("将生成文件", store.plannedOutputName)
        }
        .padding(16)
        .background(ink.field,
                    in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    /// 批量逐项清单：成功给画名/模板名，失败给画名/原因
    /// （失败项还在批量队列里可重试）。
    private func batchCard(_ summary: BatchResultSummary) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("批量清单（成功 \(summary.successCount) · 失败 \(summary.failureCount)）")
                .font(.system(size: UiSize.body).weight(.semibold))
            ForEach(summary.entries) { entry in
                VStack(alignment: .leading, spacing: 4) {
                    Text("「\(entry.artName)」")
                        .font(.system(size: UiSize.body).weight(.medium))
                    if let templateName = entry.templateName {
                        Text("模板名：\(templateName)")
                            .font(.system(size: UiSize.small))
                            .foregroundStyle(ink.accent)
                    } else {
                        Text("失败：\(entry.failureReason ?? "失败")（还在批量队列里可重试）")
                            .font(.system(size: UiSize.small))
                            .foregroundStyle(ink.danger)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(ink.field,
                    in: RoundedRectangle(cornerRadius: 16,
                                         style: .continuous))
    }

    private func infoRow(_ key: String, _ value: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text(key).foregroundStyle(ink.secondary)
            Spacer()
            Text(value).fontWeight(.medium)
                .multilineTextAlignment(.trailing)
        }
        .font(.system(size: UiSize.body))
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
                .font(.system(size: UiSize.small))
                .foregroundStyle(ink.secondary)
            Text("选哪个只是决定大按钮做什么；保存、分享、注入都可以分别做。")
                .font(.system(size: UiSize.small))
                .foregroundStyle(ink.secondary)
            if let importFormat = store.importFormat,
               importFormat != store.exportFormat {
                Text("注意：导出格式和导入格式不一样，注入后原存档会变成\(store.exportFormat.exportLabel)格式。")
                    .font(.system(size: UiSize.small).weight(.medium))
                    .foregroundStyle(ink.amberText)
            }
            writeModeRow
        }
        .disabled(store.busyMessage != nil)
        .padding(16)
        .background(ink.field,
                    in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    /// 「写到哪里」：默认另外导出；直接注入只对应用文件区内文件可选，
    /// 外部文件置灰并说明只能另外导出。注入模式下保存钮降为次要样式。
    private var writeModeRow: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Text("写到哪里")
                    .font(.system(size: UiSize.small))
                    .foregroundStyle(ink.secondary)
                Text("默认另外导出")
                    .font(.system(size: UiSize.small))
                    .foregroundStyle(ink.secondary)
                Spacer(minLength: 0)
            }
            // 去外层胶囊套娃，与分段行同口径。
            HStack(spacing: 8) {
                modeButton("另外导出", mode: .exportCopy, enabled: true)
                modeButton("直接注入", mode: .inject, enabled: store.canInject)
            }
            Text(store.canInject
                 ? "直接注入写回「\(store.injectTargetName ?? "原存档")」，"
                   + "注入前自动备份原文件为 .bak，临时校验后原子替换，"
                   + "失败自动回滚；注入需二次确认。"
                 : "这个存档是从外部打开的，拿不到原文件位置，只能另外导出；"
                   + "从应用文件区打开的存档才能直接注入。")
                .font(.system(size: UiSize.small))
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
                .font(.system(size: UiSize.body).weight(.semibold))
                .lineLimit(1)
                .frame(maxWidth: .infinity, minHeight: UiSize.button)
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
            Label(store.exportSaved ? "已保存副本到应用文件区（可再保存）" : "保存副本到应用文件区",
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
            Label(store.shared ? "已分享（可再分享）" : "分享",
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
                .font(.system(size: UiSize.small).weight(.medium))
                .foregroundStyle(ink.accent)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(12)
                .background(ink.accentBg,
                            in: RoundedRectangle(cornerRadius: 12,
                                                 style: .continuous))
        }
        if let exportError = store.exportError {
            Label(exportError, systemImage: "exclamationmark.triangle.fill")
                .font(.system(size: UiSize.small).weight(.medium))
                .foregroundStyle(ink.danger)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(12)
                .background(ink.amberBg,
                            in: RoundedRectangle(cornerRadius: 12,
                                                 style: .continuous))
        }
    }

    private var againButton: some View {
        Button("再导入一张（自动换新模板名）") {
            store.prepareNextImport()
            sheet = nil
        }
        .disabled(store.busyMessage != nil)
            .font(.system(size: UiSize.body).weight(.semibold))
            .foregroundStyle(ink.accent)
            .buttonStyle(.plain)
            .frame(maxWidth: .infinity, minHeight: UiSize.button)
    }
}
