import SwiftUI

// MARK: - 批量队列界面（手机项目页模块 / 平板左面板共用）
//
// 每项文件名 + 状态（待处理/处理中/成功/失败原因/已取消），
// 可单删、清空，忙碌时禁用增删；「添加多张图片」相册多选 /
// 文件多选；「批量导入生成（N 张）」共用当前拼图设置逐张导入、
// 只打包一次；批量 pending 时出「重新打包（批量）」只重打包。
// 无圆点装饰，字号走 UiSize 令牌，命中 ≥44（按钮 48）。

/// 队列逐项行（文件名 + 状态 + 单删）。
struct BatchQueueRows: View {
    @ObservedObject var store: MapArtStore
    let ink: Ink

    var body: some View {
        ForEach(store.batchQueue) { item in
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(item.fileName)
                        .font(.system(size: UiSize.body))
                        .foregroundStyle(ink.text)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Text(item.status.label)
                        .font(.system(size: UiSize.small))
                        .foregroundStyle(statusColor(item.status))
                }
                Spacer(minLength: 0)
                Button(role: .destructive) {
                    store.removeBatchItem(item)
                } label: {
                    Image(systemName: "trash")
                        .frame(width: 48, height: 48)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(store.busyMessage != nil)
                .accessibilityLabel("从批量队列删除 \(item.fileName)")
            }
            .frame(minHeight: 48)
        }
    }

    private func statusColor(_ status: BatchItemStatus) -> Color {
        switch status {
        case .processing, .succeeded: return ink.accent
        case .failed: return ink.danger
        case .pending, .cancelled: return ink.secondary
        }
    }
}

/// 队列控制区：提示 + 添加多张图片 / 清空 + 批量导入生成 /
/// 重新打包（批量）。
struct BatchQueueControls: View {
    @ObservedObject var store: MapArtStore
    let ink: Ink
    let actions: ScreenActions

    var body: some View {
        VStack(alignment: .leading, spacing: UiSize.spacing) {
            if let hint = store.batchImportHint {
                Text(hint)
                    .font(.system(size: UiSize.small))
                    .foregroundStyle(store.batchQueue.isEmpty
                                     ? ink.secondary : ink.amberText)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            HStack(spacing: UiSize.spacing) {
                Menu {
                    Button { actions.addBatchPhotos() } label: {
                        Label("从相册多选",
                              systemImage: "photo.on.rectangle")
                    }
                    Button { actions.addBatchFiles() } label: {
                        Label("从文件多选", systemImage: "doc.on.doc")
                    }
                } label: {
                    Label("添加多张图片",
                          systemImage: "photo.on.rectangle.angled")
                        .font(.system(size: UiSize.body).weight(.semibold))
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                        .foregroundStyle(store.busyMessage == nil
                                         ? ink.text : ink.secondary)
                        .frame(maxWidth: .infinity, minHeight: 48)
                        .background(ink.toolbarBg, in: Capsule())
                        .overlay(Capsule().stroke(ink.border,
                                                  lineWidth: 1))
                        .contentShape(Capsule())
                }
                .disabled(store.busyMessage != nil)
                Button(role: .destructive) {
                    store.clearBatchQueue()
                } label: {
                    Text("清空队列")
                        .frame(minWidth: 48, minHeight: 48)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .font(.system(size: UiSize.body).weight(.semibold))
                .disabled(store.batchQueue.isEmpty
                          || store.busyMessage != nil)
            }
            if store.hasBatchPendingPack {
                Button { store.repackBatch() } label: {
                    Label("重新打包（批量）",
                          systemImage: "shippingbox")
                }
                .buttonStyle(ProButtonStyle(background: ink.primary,
                                            foreground: .white,
                                            border: .clear,
                                            fillWidth: true))
                .disabled(store.busyMessage != nil)
            }
            Button { store.doBatchImport() } label: {
                Label("批量导入生成（\(store.batchQueue.count) 张）",
                      systemImage: "square.grid.3x3.fill")
            }
            .buttonStyle(ProButtonStyle(background: ink.primary,
                                        foreground: .white,
                                        border: .clear,
                                        fillWidth: true))
            .disabled(!store.canBatchImport)
        }
    }
}

/// 手机项目页批量队列模块（原生 List Section）。
struct BatchQueueModule: View {
    @ObservedObject var store: MapArtStore
    let ink: Ink
    let actions: ScreenActions

    var body: some View {
        Section("批量队列（\(store.batchQueue.count)/\(MapArtStore.batchQueueLimit)）") {
            if store.batchQueue.isEmpty {
                Text("队列是空的。")
                    .font(.system(size: UiSize.small))
                    .foregroundStyle(ink.secondary)
            } else {
                BatchQueueRows(store: store, ink: ink)
            }
            BatchQueueControls(store: store, ink: ink, actions: actions)
        }
    }
}

/// 平板左面板批量队列（多栏里与项目树同列）。
struct BatchQueuePanel: View {
    @ObservedObject var store: MapArtStore
    let ink: Ink
    let actions: ScreenActions

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("批量队列（\(store.batchQueue.count)/\(MapArtStore.batchQueueLimit)）")
                .font(.system(size: UiSize.small).weight(.semibold))
                .foregroundStyle(ink.secondary)
            if store.batchQueue.isEmpty {
                Text("队列是空的。")
                    .font(.system(size: UiSize.small))
                    .foregroundStyle(ink.secondary)
            } else {
                BatchQueueRows(store: store, ink: ink)
            }
            BatchQueueControls(store: store, ink: ink, actions: actions)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
