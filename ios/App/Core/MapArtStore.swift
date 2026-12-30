import CoreGraphics
import Foundation
import SwiftUI
import UIKit

// MARK: - 对外信息快照（Views 只读展示用）

/// 已选存档的展示信息（格式自动识别，不看后缀）。
struct SaveSelection {
    let name: String
    let format: SaveFormat
    let fileSize: Int64
    let mapCount: Int

    /// 存档行文案：「名 · 格式（已自动解密）· 大小 · 地图记录 N 条」。
    var label: String {
        "\(name) · \(format.importLabel)"
            + "\(format.isEncrypted ? "（已自动解密）" : "")"
            + " · \(fmtBytes(fileSize)) · 地图记录 \(mapCount) 条"
    }
}

/// 已选图片的展示信息（尺寸为解码降采样 + EXIF 校正后的像素尺寸）。
struct ImageSelection {
    let name: String
    let width: Int
    let height: Int

    var label: String { "\(name) · \(width)×\(height)" }
}

/// 导入成功那一刻的设置快照：完成页显示它，不跟之后改的设置走。
struct ImportSnapshot {
    let artName: String
    let gridW: Int
    let gridH: Int
    let backing: MapArtEngine.Backing
    /// 导入那一刻的预计增量（-1 未知），与实际增量对照显示。
    let estimate: Int64
}

// MARK: - 批量队列类型（上限 20，共用当前拼图设置快照）

/// 批量队列每项状态：待处理 / 处理中 / 成功 / 失败（带原因）/
/// 已取消。成功项在整批写完后移出队列，失败/已取消留队列可重试。
enum BatchItemStatus: Equatable {
    case pending
    case processing
    case succeeded
    case failed(String)
    case cancelled

    var label: String {
        switch self {
        case .pending: return "待处理"
        case .processing: return "处理中"
        case .succeeded: return "成功"
        case .failed(let reason): return "失败：\(reason)"
        case .cancelled: return "已取消"
        }
    }
}

/// 批量队列一项：源图已复制进应用暂存区（fileURL），fileName
/// 是原文件名（画名取它去扩展名清洗）。
struct BatchQueueItem: Identifiable, Equatable {
    let id: UUID
    let fileName: String
    let fileURL: URL
    var status: BatchItemStatus = .pending
}

/// 批量结果逐项清单一条（完成页 / 全失败提示共用）。
struct BatchResultEntry: Identifiable, Equatable {
    let id: UUID
    let fileName: String
    let artName: String
    /// 成功才有模板名；失败/已取消为 nil，原因在 failureReason。
    let templateName: String?
    let failureReason: String?
    var succeeded: Bool { failureReason == nil }
}

/// 一批的结果汇总：成功 X · 失败 Y（已取消计入失败侧呈现，
/// 原因写「已取消」）。
struct BatchResultSummary: Equatable {
    let entries: [BatchResultEntry]
    var successEntries: [BatchResultEntry] {
        entries.filter(\.succeeded)
    }
    var failureEntries: [BatchResultEntry] {
        entries.filter { !$0.succeeded }
    }
    var successCount: Int { successEntries.count }
    var failureCount: Int { failureEntries.count }
}

// MARK: - 业务编排层
//
// MapArtStore 是全部业务状态与流程的唯一入口，Views 只读状态、
// 调动作，不直接碰引擎/文件：
// - 存档：三格式识别、网易自动解密、解压到独立工作副本、扫描
//   （原存档永不修改，直接注入除外）；
// - 图片：相册/文件/应用文件区三来源解码、推荐尺寸、旋转、
//   预览防抖重算、预计增量；
// - 导入：引擎写入副本 + 打包，pending 打包失败只重打包恢复；
// - 导出：三格式（默认跟随导入格式）另外导出 / 直接注入
//   （.bak 备份 + 校验 + 原子替换，失败回滚）/ 恢复备份；
// - 背包预置、设置持久化钳制、命名校验撞名、忙碌取消与后台
//   任务保活、错误说人话（取消不弹窗）。
//
// 约定：
// - 初始化零文件操作（只读 UserDefaults），启动清理后台异步；
// - pickSave / loadImageFile 传入的 URL 是「消费式」的：无论成败
//   都会被删掉（系统选择器 asCopy 副本的生命周期归这里管）；
//   应用文件区原文件走 openLibrarySave / openLibraryImage，
//   内部先复制，原文件保留；
// - errorMessage 出现时 Views 负责 error 触感、step 变 2 时
//   success 触感（与旧界面契约一致）；注入/恢复/复制的成功
//   触感由这里发。

/// 拼图预设收藏：宽高/画质/适配/边色/背板一套，上限 8、去重、
/// 钳制后落盘 UserDefaults `mapart.puzzlePresets.v1`；
/// 重置拼图设置不删收藏。
struct PuzzlePreset: Codable, Identifiable, Equatable {
    var id: UUID = UUID()
    var gridW: Int
    var gridH: Int
    var quantBits: Int
    var adaptRaw: Int
    var borderChoice: Int
    var backingIndex: Int

    var clamped: PuzzlePreset {
        var p = self
        p.gridW = min(16, max(1, gridW))
        p.gridH = min(16, max(1, gridH))
        p.quantBits = [8, 5, 4].contains(quantBits) ? quantBits : 5
        p.adaptRaw = AdaptMode(rawValue: adaptRaw) == nil ? 0 : adaptRaw
        p.borderChoice = min(2, max(0, borderChoice))
        p.backingIndex = min(2, max(0, backingIndex))
        return p
    }
    /// 去重键（不含 id）。
    var dedupeKey: String {
        "\(gridW)|\(gridH)|\(quantBits)|\(adaptRaw)|\(borderChoice)|\(backingIndex)"
    }
}

/// 导入历史一条：doImport 成功写入，上限 50，
/// UserDefaults `mapart.importHistory.v1`（Codable JSON）。
/// 套用恢复拼图+命名+预置；再分享查 outputPath 文件还在不在。
struct ImportHistoryEntry: Codable, Identifiable, Equatable {
    var id: UUID = UUID()
    var date: Date = Date()
    var templateName: String
    var artName: String
    var gridW: Int
    var gridH: Int
    var quantBits: Int
    var adaptRaw: Int
    var borderChoice: Int
    var backingIndex: Int
    var exportFormatRaw: Int
    var outputPath: String?
    var outputName: String
    var injectedFormatRaw: Int?
    var presetEnabled: Bool
    var presetBlockId: String
    var presetSlot: Int
    var presetCount: Int
    var presetStructureName: String
    var presetStructureFollowsTemplate: Bool

    var clamped: ImportHistoryEntry {
        var e = self
        e.gridW = min(16, max(1, gridW))
        e.gridH = min(16, max(1, gridH))
        e.quantBits = [8, 5, 4].contains(quantBits) ? quantBits : 5
        e.adaptRaw = AdaptMode(rawValue: adaptRaw) == nil ? 0 : adaptRaw
        e.borderChoice = min(2, max(0, borderChoice))
        e.backingIndex = min(2, max(0, backingIndex))
        e.exportFormatRaw = SaveFormat(rawValue: exportFormatRaw) == nil
            ? SaveFormat.decryptedZip.rawValue : exportFormatRaw
        e.presetSlot = min(35, max(0, presetSlot))
        e.presetCount = min(64, max(1, presetCount))
        return e
    }
}

/// 后台读存档的产物（顶层类型，避免嵌套在 MainActor 类里
/// 带上隔离、后台构造不了）。
private struct LoadedSave {
    let root: URL
    let prefix: String
    let name: String
    let size: Int64
    let info: MapArtEngine.DbInfo
    let dest: URL
    let packEntries: Int
    let packBytes: Int64
    let format: SaveFormat
    let key: [UInt8]?
    let archiveFailed: Bool
}

/// 批量共用设置快照：点「批量导入生成」那一刻定格，
/// 全队列共用，途中改设置不串扰。
private struct BatchSettings {
    let gridW: Int
    let gridH: Int
    let quantBits: Int
    let adapt: AdaptMode
    let borderChoice: Int
    let backing: MapArtEngine.Backing
    let presetEnabled: Bool
    let presetBlockId: String
    let presetSlot: Int
    let presetCount: Int
    /// 手填结构名原文（跟随时不用，引擎用各图模板名）。
    let presetStructureName: String
    let presetFollowsTemplate: Bool
}

/// 批量逐项规划：画名/模板名/结构名在开跑前一次定好
/// （撞名后缀据此分配，失败项的名字也不被后面复用）。
private struct PlannedBatchItem {
    let item: BatchQueueItem
    let artName: String
    let templateName: String
    /// 传引擎的结构名：跟随/手填为空时传空（引擎用模板名），
    /// 手填时是防撞后的名字。
    let structureName: String
}

/// 批量已写入一项（打包/历史/汇总的原料）。
private struct BatchWrittenItem {
    let itemId: UUID
    let artName: String
    let templateName: String
    let structureName: String
    let result: MapArtEngine.Result
}

/// 批量已写入、只差打包（批量 pending，与单图 pending 分开：
/// 单图 pending 靠设置标识判断只重打包，批量 pending 有独立
/// 「重新打包（批量）」入口，点它只打包、不重复写引擎）。
private struct BatchPendingPack {
    let summary: BatchResultSummary
    let aggregate: MapArtEngine.Result
    let snapshot: ImportSnapshot
    /// 导出名基底：成功多张用「批量N张」，只成功一张用该画名。
    let exportBaseName: String
    /// 每张成功一条历史草稿（输出路径/名打包成功后填）。
    let historyDrafts: [ImportHistoryEntry]
}

/// 批量进度前缀（第 i/N 张「画名」/ 打包阶段）：引擎在后台
/// 线程回调进度，前缀靠这个带锁盒子跨线程读。
private final class BatchProgressLabel: @unchecked Sendable {
    private let lock = NSLock()
    private var text = ""
    var value: String {
        get { lock.lock(); defer { lock.unlock() }; return text }
        set { lock.lock(); text = newValue; lock.unlock() }
    }
}

@MainActor
final class MapArtStore: ObservableObject {

    // MARK: 流程与忙碌状态

    /// 0 编辑中 / 2 导入完成（完成页据此弹出）。
    @Published var step = 0
    var isDone: Bool { step == 2 }

    /// 非 nil 表示忙碌中，文案即遮罩阶段文案。
    @Published var busyMessage: String?
    /// 当前忙碌操作能不能取消（读图/复制/恢复备份不能，
    /// 取消按钮就不出现，免得点了没反应）。
    @Published var busyCancellable = false
    /// 根 alert 错误文案（完成页打开时的导出类错误走 exportError）。
    @Published var errorMessage: String?
    /// 预览图与当前设置是否一致：设置刚改完、预览还在算时为
    /// false，这段时间禁止导入，免得拿旧预览图配新宽高导错。
    @Published var previewReady = false
    @Published private(set) var rotating = false

    // MARK: 已选存档 / 图片

    @Published private(set) var saveInfo: SaveSelection?
    @Published private(set) var imageInfo: ImageSelection?
    var saveLabel: String? { saveInfo?.label }
    var imageLabel: String? { imageInfo?.label }
    var hasSave: Bool { saveInfo != nil }
    var hasImage: Bool { sourceImage != nil }
    var importFormat: SaveFormat? { saveInfo?.format }

    @Published private(set) var sourceImage: CGImage?
    /// 量化后的预览图（与写入存档像素一致，切画质即变）。
    @Published private(set) var processedImage: UIImage?
    /// 预计增量字节数（已含 ×1.15 余量），-1 表示未算/算中。
    @Published private(set) var estimate: Int64 = -1

    // MARK: 导出状态

    /// 完成页导出格式三选一，默认跟随导入格式，可改选后重新打包。
    @Published var exportFormat: SaveFormat = .decryptedZip {
        didSet {
            guard oldValue != exportFormat else { return }
            // 改格式后旧保存/分享标记不再代表当前格式产物；
            // 已注入标记不清：injectedFormat 记录注入时的格式，
            // injected 按当前格式比对，切回原格式标记自动回来。
            exportSaved = false
            shared = false
            restoredBackup = false
            exportMessage = nil
            // 改格式更新当前历史条目（完成态才算，导入途中不串）。
            if step == 2 { updateCurrentHistoryFormat() }
        }
    }
    /// 写到哪里：默认另外导出；直接注入仅应用文件区内文件可选。
    @Published var writeMode: SaveWriteMode = .exportCopy
    /// 当前 outputURL 实际打包的格式（与 exportFormat 不同要重打包）。
    @Published private(set) var outputFormat: SaveFormat?
    @Published private(set) var result: MapArtEngine.Result?
    @Published private(set) var outputURL: URL?
    @Published private(set) var resultSnapshot: ImportSnapshot?
    @Published var copied = false
    @Published var exportSaved = false
    @Published var shared = false
    /// 注入成功时的导出格式；injected = 与当前格式比对相等。
    @Published private(set) var injectedFormat: SaveFormat?
    var injected: Bool {
        injectedFormat != nil && injectedFormat == exportFormat
    }
    @Published var copiedUsage = false
    /// 拼图预设收藏（上限 8）与导入历史（上限 50）。
    @Published private(set) var puzzlePresets: [PuzzlePreset] = []
    @Published private(set) var importHistory: [ImportHistoryEntry] = []
    private var currentHistoryId: UUID?
    /// 尺寸是否手动定过（手动步进/滑杆/套预设收藏置位；
    /// 自动推荐只在未手动时覆盖，显式推荐钮可覆盖并清位）。
    @Published private(set) var sizeManuallySet = false
    private var suppressSizeManualMark = false
    /// 已用 .bak 恢复原存档（完成页状态行据此显示「已恢复」）。
    @Published private(set) var restoredBackup = false
    /// 非阻断提示（归档失败等）：根界面以提示条显示，不冒充错误。
    @Published var noticeMessage: String?
    /// 原存档旁有没有 .bak 备份（恢复备份入口据此显示）。
    @Published private(set) var backupAvailable = false
    /// 完成页内联反馈（完成页打开时根 alert 弹不出来放这里）。
    @Published var exportMessage: String?
    @Published var exportError: String?
    /// 引擎已写入、只差重新打包（pending 提示据此显示，
    /// 设置改没改由 pendingMatches 判断）。
    @Published private(set) var hasPendingPack = false

    // MARK: 批量队列状态（上限 20）

    static let batchQueueLimit = 20
    @Published private(set) var batchQueue: [BatchQueueItem] = []
    /// 最近一批结果汇总（完成页批量清单 / 使用说明据此呈现；
    /// 单图导入、换图、换存档时清掉）。
    @Published private(set) var batchSummary: BatchResultSummary?
    /// 批量已写入副本、只差重新打包（「重新打包（批量）」入口
    /// 据此显示；与单图 hasPendingPack 互斥推进，见 doImport /
    /// doBatchImport 的互相拦截）。
    @Published private(set) var hasBatchPendingPack = false
    private var batchPending: BatchPendingPack?
    /// 当前结果的导出名基底覆盖（批量结果用「批量N张」/首张
    /// 成功画名，单图结果为 nil 走画名）。
    private var resultExportBaseName: String?
    /// 当前批量结果对应的全部历史条目 id（改导出格式时一起更新）。
    private var currentBatchHistoryIds: [UUID] = []

    var batchQueueRemainingCapacity: Int {
        max(0, Self.batchQueueLimit - batchQueue.count)
    }

    /// 「批量导入生成（N 张）」能不能点：非忙碌、非旋转、已打开
    /// 存档、队列非空、无任一 pending 待重打包、预置结构名无错。
    /// 单图模板名/画名不参与批量，不拦。
    var canBatchImport: Bool {
        busyMessage == nil && !rotating && worldRoot != nil
            && !batchQueue.isEmpty && !hasBatchPendingPack
            && !hasPendingPack && presetStructureNameError == nil
    }

    /// 批量区提示文案（忙碌时不显示）。
    var batchImportHint: String? {
        if busyMessage != nil { return nil }
        if hasBatchPendingPack {
            return "上一批已写入存档副本、只差打包，先点「重新打包（批量）」，不会重复写入。"
        }
        if hasPendingPack {
            return "上一张已写入存档副本、只差打包，先点「导入生成」只重新打包，再批量导入。"
        }
        if batchQueue.isEmpty {
            return "添加多张图片后共用当前拼图设置逐张导入、只打包一次（最多 20 张，每张画名取文件名）。"
        }
        if saveInfo == nil {
            return "还差：打开存档，齐了就能批量导入生成。"
        }
        if let error = presetStructureNameError { return error }
        return nil
    }

    /// 只有应用文件区内的文件能直接注入；外部文件为 false 置灰。
    var canInject: Bool { sourceFileURL != nil }
    var injectTargetName: String? { sourceFileURL?.lastPathComponent }
    /// 文件浏览器禁删：当前原存档/注入目标与当前导出文件。
    var protectedFilePaths: Set<String> {
        var paths: Set<String> = []
        if let sourceFileURL { paths.insert(sourceFileURL.path) }
        if let outputURL { paths.insert(outputURL.path) }
        return paths
    }
    /// 按当前导出格式将要生成的文件名（完成页预览用）。
    var plannedOutputName: String {
        // 导出名以画名为基底（无画名才退存档名），与安卓同口径；
        // 批量结果用批量基底（成功多张「批量N张」、只成功一张
        // 用该画名），完成页改格式重打包也走同一基底。
        let base = resultExportBaseName
            ?? (effectiveArtName.isEmpty
                ? (saveInfo?.name ?? "") : effectiveArtName)
        return exportFormat.outputFileName(
            base: MapArtNaming.sanitizeFileBase(base))
    }
    /// 导出文件还在不在：文件可能被用户在文件 App/浏览器里删掉，
    /// outputURL 非空不等于文件还在，保存/分享按钮据此置灰。
    var outputFileExists: Bool {
        guard let outputURL else { return false }
        return FileManager.default.fileExists(atPath: outputURL.path)
    }

    // 完成页快照的便捷读法（无结果时给中性默认值）。
    var resultArtName: String { resultSnapshot?.artName ?? "" }
    var resultGridW: Int { resultSnapshot?.gridW ?? 0 }
    var resultGridH: Int { resultSnapshot?.gridH ?? 0 }
    var resultBacking: MapArtEngine.Backing {
        resultSnapshot?.backing ?? .smoothStone
    }
    var resultEstimate: Int64 { resultSnapshot?.estimate ?? -1 }

    // MARK: 拼图设置（持久化，读回逐项钳制；赋值即钳制+落盘+
    // 防抖重算预览，Views 不用再 onChange 逐项接线）

    @Published var gridW = 4 {
        didSet {
            gridW = min(16, max(1, gridW))
            if !suppressSizeManualMark && oldValue != gridW {
                sizeManuallySet = true
                persist(true, key: "sizeManuallySet")
            }
            persist(gridW, key: "gridW")
            schedulePreviewRefresh()
        }
    }
    @Published var gridH = 4 {
        didSet {
            gridH = min(16, max(1, gridH))
            if !suppressSizeManualMark && oldValue != gridH {
                sizeManuallySet = true
                persist(true, key: "sizeManuallySet")
            }
            persist(gridH, key: "gridH")
            schedulePreviewRefresh()
        }
    }

    /// 程序化设尺寸（推荐/旋转/重置/读回）：不算手动。
    private func setGridProgrammatic(w: Int, h: Int) {
        suppressSizeManualMark = true
        gridW = w
        gridH = h
        suppressSizeManualMark = false
    }
    private func setSizeManuallySet(_ value: Bool) {
        sizeManuallySet = value
        persist(value, key: "sizeManuallySet")
    }
    /// 画质：8 原图 / 5 均衡（默认）/ 4 省体积。
    @Published var quantBits = 5 {
        didSet {
            if ![8, 5, 4].contains(quantBits) { quantBits = 5 }
            persist(quantBits, key: "quantBits")
            schedulePreviewRefresh()
        }
    }
    @Published var adapt: AdaptMode = .crop {
        didSet {
            persist(adapt.rawValue, key: "adapt")
            schedulePreviewRefresh()
        }
    }
    /// 留边边色：0 平均色（默认）/ 1 黑 / 2 白。
    @Published var borderChoice = 0 {
        didSet {
            borderChoice = min(2, max(0, borderChoice))
            persist(borderChoice, key: "borderChoice")
            schedulePreviewRefresh()
        }
    }
    @Published var backing: MapArtEngine.Backing = .smoothStone {
        didSet {
            persist(backingIndex, key: "backing")
            schedulePreviewRefresh()
        }
    }
    @Published var templateName = "mapart:海报1" {
        didSet {
            if templateName.count > MapArtNaming.inputLimit {
                templateName = String(
                    templateName.prefix(MapArtNaming.inputLimit))
            }
            persist(templateName, key: "templateName")
            scheduleRenameEstimateRefresh()
        }
    }
    /// 地图画名，可空（空用模板名冒号后部分）。
    @Published var artName = "海报1" {
        didSet {
            if artName.count > MapArtNaming.inputLimit {
                artName = String(artName.prefix(MapArtNaming.inputLimit))
            }
            persist(artName, key: "artName")
            scheduleRenameEstimateRefresh()
        }
    }

    // MARK: 背包预置方块（默认关，导入时替换写入玩家背包指定格）

    @Published var presetEnabled = false {
        didSet {
            persist(presetEnabled, key: "presetEnabled")
            schedulePreviewRefresh()
        }
    }
    @Published var presetBlockId = "minecraft:structure_block" {
        didSet {
            if !MapArtEngine.InventoryPreset.hiddenBlocks.contains(
                where: { $0.id == presetBlockId }) {
                presetBlockId = "minecraft:structure_block"
            }
            persist(presetBlockId, key: "presetBlockId")
            schedulePreviewRefresh()
        }
    }
    /// 背包格 0...35（0...8 快捷栏，9...35 背包），默认格 0。
    @Published var presetSlot = 0 {
        didSet {
            presetSlot = min(35, max(0, presetSlot))
            persist(presetSlot, key: "presetSlot")
            schedulePreviewRefresh()
        }
    }
    @Published var presetCount = 1 {
        didSet {
            presetCount = min(64, max(1, presetCount))
            persist(presetCount, key: "presetCount")
            schedulePreviewRefresh()
        }
    }
    /// 结构方块预填的结构名（手填值；跟随时显示模板名）。
    @Published var presetStructureName = "" {
        didSet {
            if presetStructureName.count > MapArtNaming.inputLimit {
                presetStructureName = String(
                    presetStructureName.prefix(MapArtNaming.inputLimit))
            }
            persist(presetStructureName, key: "presetStructureName")
            schedulePreviewRefresh()
        }
    }
    /// 结构名是否跟随本次模板名（手改输入框时 Views 置 false）。
    @Published var presetStructureFollowsTemplate = true {
        didSet {
            persist(presetStructureFollowsTemplate,
                    key: "presetStructureFollowsTemplate")
            schedulePreviewRefresh()
        }
    }

    /// 结构名实际值：跟随时是本次模板名，不跟随时是手填值
    /// （手填为空时引擎兜底用模板名，这里显示空方便改）。
    var effectivePresetStructureName: String {
        presetStructureFollowsTemplate
            ? normalizedTemplateName : presetStructureName
    }

    /// 传给引擎的预置参数快照（结构名跟随时传空，引擎用模板名）。
    var inventoryPresetOptions: MapArtEngine.InventoryPreset {
        MapArtEngine.InventoryPreset(
            enabled: presetEnabled, blockId: presetBlockId,
            slot: presetSlot, count: presetCount,
            structureName: presetStructureFollowsTemplate
                ? "" : presetStructureName)
    }

    /// 左面板只读树用的预置摘要。
    var presetSummaryText: String {
        guard presetEnabled else { return "关" }
        return "\(MapArtEngine.InventoryPreset.label(for: presetBlockId))"
            + " · \(MapArtEngine.InventoryPreset.slotLabel(presetSlot))"
            + " ×\(presetCount)"
    }

    // MARK: 内部状态（不对外）

    private var worldRoot: URL?
    /// 当前存档副本所在的解压目录（每次选存档一个新目录，
    /// 选错/取消不毁掉上一个选好的）。
    private var workDir: URL?
    private var zipPrefix = ""
    /// 网易加密存档的密钥（默认或反推的自定义密钥），回加密用
    /// 同一把；明文导入时为 nil，导出加密版用默认密钥。
    private var cryptoKey: [UInt8]?
    /// 应用文件区内的原存档文件（从自研浏览器打开时才有）；
    /// 外部文件为 nil，只能另外导出。
    private var sourceFileURL: URL?
    /// 存档已有模板名集合（撞名检查；导入成功后新名加入）。
    private(set) var templateNames: Set<String> = []
    /// 选存档时算好的打包预检数据（条目数含文件夹 / 未压缩
    /// 总字节）：导入前先查，超限直接报错，不写引擎、不进
    /// pending 死循环。
    private var packEntryCount = 0
    private var packTotalBytes: Int64 = 0
    /// 未量化拼图（导入交给引擎量化，不双重量化）。
    private var processedCG: CGImage?
    /// 源图代际：换图/旋转就 +1。pending 标识和旋转结果
    /// 丢弃都靠它。
    private var sourceGeneration = 0
    private var pendingResult: MapArtEngine.Result?
    private var pendingKey: String?
    private var refreshTask: Task<Void, Never>?
    /// 预览拆缓存：拼图/切块只跟源图+尺寸+适配+边色走，
    /// 改画质/背板/预置/命名时复用，只重估算与预览图。
    private var tilesCacheKey: String?
    private var tilesCache: (processed: CGImage, tiles: [[UInt8]])?
    private var refreshGeneration = 0
    private var currentProgress: ProgressAdapter?
    /// 忙碌状态归属：每个操作领一个序号，只有自己能结束自己的
    /// 忙碌状态，旧操作的迟到回调不能清掉新操作的遮罩。
    private var busyOwnerCounter = 0
    private var activeBusyOwner = 0
    private var bgTask: UIBackgroundTaskIdentifier = .invalid
    private var bgOwner = 0
    /// 相册读图操作序号：photoLoadStarted 领、读完/失败还。
    private var photoOp: Int?

    /// 版本号读 Bundle，界面不写死，兜底 2.0.1。
    static var appVersion: String {
        Bundle.main.object(
            forInfoDictionaryKey: "CFBundleShortVersionString")
            as? String ?? "2.0.1"
    }

    // MARK: 初始化（零文件操作）

    init() {
        loadPersistedSettings()
        loadPuzzlePresets()
        loadImportHistory()
        // 启动路径不做同步文件 IO：建目录/迁移旧导出/清上次
        // 工作副本全部后台异步（清理只删早于启动时刻的副本，
        // 不会误删本次新建的，见 AppFiles）。
        let launchedAt = Date()
        Task.detached(priority: .background) {
            AppFiles.performStartupMaintenance(launchedAt: launchedAt)
        }
    }

    private var backingIndex: Int {
        switch backing {
        case .smoothStone: return 0
        case .quartz: return 1
        case .none: return 2
        }
    }

    private func persist(_ value: Any, key: String) {
        UserDefaults.standard.set(value, forKey: "mapart.\(key)")
    }

    /// 读回上次设置，逐项夹回合法范围（默认值被改坏也不崩、
    /// 不越界）。先全部读进局部变量再赋值，赋值触发的落盘
    /// 不会覆盖还没读的项。已选存档/图片不恢复。
    private func loadPersistedSettings() {
        let defaults = UserDefaults.standard
        func intValue(_ key: String) -> Int? {
            defaults.object(forKey: "mapart.\(key)") as? Int
        }
        func boolValue(_ key: String) -> Bool? {
            defaults.object(forKey: "mapart.\(key)") as? Bool
        }
        let savedGridW = intValue("gridW")
        let savedGridH = intValue("gridH")
        let savedQuant = intValue("quantBits")
        let savedAdapt = intValue("adapt")
        let savedBorder = intValue("borderChoice")
        let savedBacking = intValue("backing")
        let savedTemplate = defaults.string(forKey: "mapart.templateName")
        let savedArt = defaults.string(forKey: "mapart.artName")
        let savedPresetEnabled = boolValue("presetEnabled")
        let savedPresetBlock = defaults.string(
            forKey: "mapart.presetBlockId")
        let savedPresetSlot = intValue("presetSlot")
        let savedPresetCount = intValue("presetCount")
        let savedPresetName = defaults.string(
            forKey: "mapart.presetStructureName")
        let savedPresetFollows = boolValue(
            "presetStructureFollowsTemplate")
        let savedSizeManual = boolValue("sizeManuallySet")
        suppressSizeManualMark = true
        defer { suppressSizeManualMark = false }

        if let savedGridW { gridW = min(16, max(1, savedGridW)) }
        if let savedGridH { gridH = min(16, max(1, savedGridH)) }
        if let savedQuant, [8, 5, 4].contains(savedQuant) {
            quantBits = savedQuant
        }
        if let savedAdapt, let restored = AdaptMode(rawValue: savedAdapt) {
            adapt = restored
        }
        if let savedBorder, (0...2).contains(savedBorder) {
            borderChoice = savedBorder
        }
        if let savedBacking {
            switch savedBacking {
            case 1: backing = .quartz
            case 2: backing = .none
            default: backing = .smoothStone
            }
        }
        if let savedTemplate, !savedTemplate.isEmpty,
           savedTemplate.count <= MapArtNaming.lengthLimit {
            templateName = savedTemplate
        }
        if let savedArt, savedArt.count <= MapArtNaming.lengthLimit {
            artName = savedArt
        }
        if let savedPresetEnabled { presetEnabled = savedPresetEnabled }
        if let savedPresetBlock,
           MapArtEngine.InventoryPreset.hiddenBlocks.contains(
               where: { $0.id == savedPresetBlock }) {
            presetBlockId = savedPresetBlock
        }
        if let savedPresetSlot {
            presetSlot = min(35, max(0, savedPresetSlot))
        }
        if let savedPresetCount {
            presetCount = min(64, max(1, savedPresetCount))
        }
        if let savedPresetName,
           savedPresetName.count <= MapArtNaming.inputLimit {
            presetStructureName = savedPresetName
        }
        if let savedPresetFollows {
            presetStructureFollowsTemplate = savedPresetFollows
        }
        if let savedSizeManual { sizeManuallySet = savedSizeManual }
    }

    // MARK: 拼图预设收藏 / 导入历史（UserDefaults JSON）

    private func loadPuzzlePresets() {
        guard let data = UserDefaults.standard
            .data(forKey: "mapart.puzzlePresets.v1"),
              let decoded = try? JSONDecoder()
                .decode([PuzzlePreset].self, from: data) else { return }
        var seen: Set<String> = []
        puzzlePresets = decoded.map(\.clamped).filter {
            seen.insert($0.dedupeKey).inserted
        }.prefix(8).map { $0 }
    }

    private func persistPuzzlePresets() {
        if let data = try? JSONEncoder().encode(puzzlePresets) {
            UserDefaults.standard.set(data,
                                      forKey: "mapart.puzzlePresets.v1")
        }
    }

    /// 收藏当前拼图设置：去重（已有则置顶不重复），上限 8 丢最旧。
    func addCurrentPuzzlePreset() {
        let preset = PuzzlePreset(
            gridW: gridW, gridH: gridH, quantBits: quantBits,
            adaptRaw: adapt.rawValue, borderChoice: borderChoice,
            backingIndex: backingIndex).clamped
        puzzlePresets.removeAll { $0.dedupeKey == preset.dedupeKey }
        puzzlePresets.insert(preset, at: 0)
        if puzzlePresets.count > 8 {
            puzzlePresets = Array(puzzlePresets.prefix(8))
        }
        persistPuzzlePresets()
        noticeMessage = "已收藏当前拼图设置"
        Haptics.success()
    }

    /// 套用收藏：尺寸算手动定过，之后换图不被自动推荐覆盖。
    func applyPuzzlePreset(_ preset: PuzzlePreset) {
        guard busyMessage == nil else { return }
        let p = preset.clamped
        setGridProgrammatic(w: p.gridW, h: p.gridH)
        setSizeManuallySet(true)
        quantBits = p.quantBits
        adapt = AdaptMode(rawValue: p.adaptRaw) ?? .crop
        borderChoice = p.borderChoice
        backing = p.backingIndex == 1 ? .quartz
            : (p.backingIndex == 2 ? .none : .smoothStone)
        refreshPreview()
    }

    func deletePuzzlePreset(_ preset: PuzzlePreset) {
        puzzlePresets.removeAll { $0.id == preset.id }
        persistPuzzlePresets()
    }

    private func loadImportHistory() {
        guard let data = UserDefaults.standard
            .data(forKey: "mapart.importHistory.v1"),
              let decoded = try? JSONDecoder()
                .decode([ImportHistoryEntry].self, from: data)
        else { return }
        importHistory = decoded.map(\.clamped).prefix(50).map { $0 }
    }

    private func persistImportHistory() {
        if let data = try? JSONEncoder().encode(importHistory) {
            UserDefaults.standard.set(data,
                                      forKey: "mapart.importHistory.v1")
        }
    }

    private func recordImportHistory(entry: ImportHistoryEntry,
                                     makeCurrent: Bool = true) {
        importHistory.insert(entry.clamped, at: 0)
        if importHistory.count > 50 {
            importHistory = Array(importHistory.prefix(50))
        }
        if makeCurrent { currentHistoryId = entry.id }
        persistImportHistory()
    }

    /// 改导出格式/重新打包/注入后，更新当前历史条目
    /// （批量结果的全部条目一起更新，不留旧格式/旧文件名）。
    private func updateCurrentHistoryFormat() {
        var ids = Set(currentBatchHistoryIds)
        if let currentHistoryId { ids.insert(currentHistoryId) }
        guard !ids.isEmpty else { return }
        var changed = false
        for index in importHistory.indices
        where ids.contains(importHistory[index].id) {
            importHistory[index].exportFormatRaw = exportFormat.rawValue
            importHistory[index].outputName = plannedOutputName
            if let outputURL, outputFormat == exportFormat {
                importHistory[index].outputPath = outputURL.path
            }
            importHistory[index].injectedFormatRaw =
                injectedFormat?.rawValue
            changed = true
        }
        if changed { persistImportHistory() }
    }

    func deleteHistoryEntry(_ entry: ImportHistoryEntry) {
        importHistory.removeAll { $0.id == entry.id }
        if currentHistoryId == entry.id { currentHistoryId = nil }
        currentBatchHistoryIds.removeAll { $0 == entry.id }
        persistImportHistory()
    }

    func clearImportHistory() {
        importHistory = []
        currentHistoryId = nil
        currentBatchHistoryIds = []
        persistImportHistory()
    }

    /// 套用历史：拼图+命名+背包预置+导出格式一起恢复。
    func applyHistoryEntry(_ entry: ImportHistoryEntry) {
        guard busyMessage == nil else { return }
        let e = entry.clamped
        setGridProgrammatic(w: e.gridW, h: e.gridH)
        setSizeManuallySet(true)
        quantBits = e.quantBits
        adapt = AdaptMode(rawValue: e.adaptRaw) ?? .crop
        borderChoice = e.borderChoice
        backing = e.backingIndex == 1 ? .quartz
            : (e.backingIndex == 2 ? .none : .smoothStone)
        templateName = e.templateName
        artName = e.artName
        presetEnabled = e.presetEnabled
        if MapArtEngine.InventoryPreset.hiddenBlocks.contains(
            where: { $0.id == e.presetBlockId }) {
            presetBlockId = e.presetBlockId
        }
        presetSlot = e.presetSlot
        presetCount = e.presetCount
        presetStructureName = e.presetStructureName
        presetStructureFollowsTemplate =
            e.presetStructureFollowsTemplate
        // 套用历史不是当前导入结果：先断开当前条目链接，
        // 改格式不串写到上一条历史。
        currentHistoryId = nil
        currentBatchHistoryIds = []
        if let format = SaveFormat(rawValue: e.exportFormatRaw) {
            exportFormat = format
        }
        refreshPreview()
        noticeMessage = "已套用历史设置：\(e.templateName)"
    }

    // MARK: 使用说明（分享附带 / 完成页复制，快照口径）

    /// 当前结果的使用说明：未注入绝不写已注入。
    /// 批量结果列全部成功模板名，失败项明说没写入。
    var usageInstructionsText: String {
        if let summary = batchSummary, summary.successCount > 0 {
            return batchUsageInstructionsText(summary)
        }
        let tpl = result?.templateName ?? normalizedTemplateName
        let art = resultSnapshot?.artName ?? effectiveArtName
        let w = resultSnapshot?.gridW ?? gridW
        let h = resultSnapshot?.gridH ?? gridH
        let backingMode = resultSnapshot?.backing ?? backing
        var lines = [
            "地图画「\(art)」使用说明",
            "模板名：\(tpl)（进游戏填这个）",
            "尺寸：\(w) × \(h) 块（编号 1-1…\(h)-\(w)，行-列）· 背板：\(backingMode == .none ? "无" : (backingMode == .quartz ? "石英块" : "平滑石头"))",
            "导出格式：\(exportFormat.exportLabel) · 文件：\(plannedOutputName)",
        ]
        if injected {
            lines.append("状态：已直接注入原存档（有 .bak 备份可恢复）。")
        } else if restoredBackup {
            lines.append("状态：已用 .bak 恢复原存档，这份是另外导出的新存档。")
        } else {
            lines.append("状态：另外导出的新存档，未注入原存档；把文件导入游戏后再加载。")
        }
        if let result, result.inventoryPreset.enabled {
            lines.append("背包预置：\(result.inventoryPreset.summary)")
        }
        lines.append("用法：进游戏拿结构方块（需创造 / OP），填模板名加载整面墙。先在空地试加载确认朝向，再正式放；生成位置错了会覆盖那里的方块，游戏里没有撤销。")
        return lines.joined(separator: "\n")
    }

    private func batchUsageInstructionsText(
        _ summary: BatchResultSummary) -> String {
        let w = resultSnapshot?.gridW ?? gridW
        let h = resultSnapshot?.gridH ?? gridH
        let backingMode = resultSnapshot?.backing ?? backing
        var lines = [
            "地图画批量导入使用说明（成功 \(summary.successCount) · 失败 \(summary.failureCount)）",
            "模板名（进游戏填这些）：",
        ]
        for entry in summary.successEntries {
            lines.append("「\(entry.artName)」：\(entry.templateName ?? "")")
        }
        lines.append(
            "每张尺寸：\(w) × \(h) 块（编号 1-1…\(h)-\(w)，行-列）· 背板：\(backingMode == .none ? "无" : (backingMode == .quartz ? "石英块" : "平滑石头"))")
        lines.append(
            "导出格式：\(exportFormat.exportLabel) · 文件：\(plannedOutputName)")
        if injected {
            lines.append("状态：已直接注入原存档（有 .bak 备份可恢复）。")
        } else if restoredBackup {
            lines.append("状态：已用 .bak 恢复原存档，这份是另外导出的新存档。")
        } else {
            lines.append("状态：另外导出的新存档，未注入原存档；把文件导入游戏后再加载。")
        }
        if let result, result.inventoryPreset.enabled {
            lines.append("背包预置：\(result.inventoryPreset.summary)")
        }
        if summary.failureCount > 0 {
            lines.append("没写入的 \(summary.failureCount) 张（还在应用批量队列里可重试）：")
            for entry in summary.failureEntries {
                lines.append(
                    "「\(entry.artName)」：\(entry.failureReason ?? "失败")")
            }
        }
        lines.append("用法：进游戏拿结构方块（需创造 / OP），逐个填模板名加载整面墙。先在空地试加载确认朝向，再正式放；生成位置错了会覆盖那里的方块，游戏里没有撤销。")
        return lines.joined(separator: "\n")
    }

    func copyUsageInstructions() {
        UIPasteboard.general.string = usageInstructionsText
        copiedUsage = true
        noticeMessage = "已复制使用说明"
        Haptics.success()
    }

    /// 历史条目的使用说明（再分享附带，口径同完成页）。
    func usageInstructionsText(for entry: ImportHistoryEntry) -> String {
        let format = SaveFormat(rawValue: entry.exportFormatRaw)
            ?? .decryptedZip
        var lines = [
            "地图画「\(entry.artName)」使用说明",
            "模板名：\(entry.templateName)（进游戏填这个）",
            "尺寸：\(entry.gridW) × \(entry.gridH) 块（编号 1-1…\(entry.gridH)-\(entry.gridW)，行-列）",
            "导出格式：\(format.exportLabel) · 文件：\(entry.outputName)",
        ]
        if entry.injectedFormatRaw == entry.exportFormatRaw {
            lines.append("状态：已直接注入原存档（有 .bak 备份可恢复）。")
        } else {
            lines.append("状态：另外导出的新存档，未注入原存档；把文件导入游戏后再加载。")
        }
        lines.append("用法：进游戏拿结构方块（需创造 / OP），填模板名加载整面墙。先在空地试加载确认朝向，再正式放。")
        return lines.joined(separator: "\n")
    }

    // MARK: 命名校验 / 撞名（规则在 MapArtNaming）

    var normalizedTemplateName: String {
        MapArtNaming.normalizedTemplateName(templateName)
    }

    var templateNameError: String? {
        MapArtNaming.templateNameError(templateName)
    }

    var artNameError: String? {
        MapArtNaming.artNameError(artName)
    }

    /// 预置结构名校验：只在开启预置 + 结构方块 + 手填时查
    /// （跟随时就是模板名，模板名校验已覆盖）；手填为空放行。
    var presetStructureNameError: String? {
        guard presetEnabled,
              presetBlockId == "minecraft:structure_block",
              !presetStructureFollowsTemplate else { return nil }
        return MapArtNaming.structureNameError(presetStructureName)
    }

    /// 与存档已有模板撞名（规范化后比，大小写命名空间同名算撞）。
    var templateNameTaken: Bool {
        templateNames.contains {
            MapArtNaming.templateNamesCollide($0, templateName)
        }
    }

    /// 实际写入的地图画名（空名时与引擎兜底一致）。
    var effectiveArtName: String {
        MapArtNaming.effectiveArtName(artName: artName,
                                      templateName: templateName)
    }

    /// 编号范围文案：1-1 或 1-1…H-W（行-列）。
    var numberingRangeText: String {
        gridW == 1 && gridH == 1 ? "1-1" : "1-1…\(gridH)-\(gridW)"
    }

    /// 当前设置对应的导入标识：pending 打包恢复靠它判断设置
    /// 改没改。拼图由源图代际 + 宽高 + 适配 + 边色唯一决定；
    /// 背包预置也进标识，改了预置不能只重打包冒充新设置。
    private var currentImportKey: String {
        [normalizedTemplateName, effectiveArtName,
         "\(gridW)", "\(gridH)", "\(quantBits)", "\(backing)",
         "\(adapt.rawValue)", "\(borderChoice)", "\(sourceGeneration)",
         "\(presetEnabled)", presetBlockId, "\(presetSlot)",
         "\(presetCount)", effectivePresetStructureName]
            .joined(separator: "|")
    }

    /// 副本里已有这次的模板、只差重新打包（设置与写入时一致）。
    var pendingMatches: Bool {
        pendingResult != nil && pendingKey == currentImportKey
    }

    private func setPending(result: MapArtEngine.Result, key: String) {
        pendingResult = result
        pendingKey = key
        hasPendingPack = true
    }

    private func clearPending() {
        pendingResult = nil
        pendingKey = nil
        hasPendingPack = false
    }

    // MARK: 能不能导入 / 缺项提示

    var canProceed: Bool {
        worldRoot != nil && sourceImage != nil && busyMessage == nil
    }

    /// 「导入生成」能不能点：非忙碌、非旋转、已选存档、预览
    /// 就绪、双命名 + 结构名无错、模板名未撞（或 pending 匹配）。
    var canImport: Bool {
        busyMessage == nil && !rotating && worldRoot != nil
            && processedCG != nil && previewReady
            && templateNameError == nil && artNameError == nil
            && presetStructureNameError == nil
            && (!templateNameTaken || pendingMatches)
    }

    /// 缺项提示条文案（忙碌时不显示，命名错误在输入框下显示）。
    /// 缺项提示唯一真源，顺序：存档/图片→旋转→预览→撞名→命名错误。
    var importHint: String? {
        if busyMessage != nil { return nil }
        var missing: [String] = []
        if saveInfo == nil { missing.append("打开存档") }
        if sourceImage == nil { missing.append("选择图片") }
        if !missing.isEmpty {
            return "还差：" + missing.joined(separator: "、")
                + "，齐了就能导入生成。"
        }
        if rotating { return "正在旋转图片，等一下再导入。" }
        if !previewReady { return "预览计算中，算好就能导入生成。" }
        if templateNameTaken && !pendingMatches {
            return "存档里已有同名模板，换个模板名再导入。"
        }
        if let error = templateNameError ?? artNameError
            ?? presetStructureNameError { return error }
        return nil
    }

    /// 旧结果失效（换图/旋转/换存档）：清结果与全部导出标记，
    /// step 回 0；已导出的文件保留在文件区不清。
    func invalidateResult(keepOutputFile: Bool = true) {
        _ = keepOutputFile
        result = nil
        resultSnapshot = nil
        outputURL = nil
        outputFormat = nil
        copied = false
        copiedUsage = false
        exportSaved = false
        shared = false
        injectedFormat = nil
        restoredBackup = false
        exportMessage = nil
        exportError = nil
        currentHistoryId = nil
        currentBatchHistoryIds = []
        batchSummary = nil
        resultExportBaseName = nil
        step = 0
    }

    /// 再导入一张：模板名尾数 +1（无数字加 2，撞名续 +1，
    /// ≤128 字），画名同步尾数；完成页关闭后调用。
    func prepareNextImport() {
        func bumped(_ name: String) -> String {
            var stem = name
            var number = 2
            if let match = name.range(of: "[0-9]+$",
                                      options: .regularExpression) {
                number = (Int(name[match]) ?? 1) + 1
                stem = String(name[..<match.lowerBound])
            }
            var candidate = stem + String(number)
            while candidate.unicodeScalars.count > 128 {
                stem.removeLast()
                candidate = stem + String(number)
            }
            return candidate
        }
        var next = bumped(templateName)
        var guardCount = 0
        while templateNames.contains(where: {
            MapArtNaming.templateNamesCollide($0, next)
        }) && guardCount < 1000 {
            next = bumped(next)
            guardCount += 1
        }
        // 画名尾数与最终模板名同步（撞名续 +1 时也跟上；
        // 画名为空时跟随模板名，不用改）。
        if !artName.trimmingCharacters(in: .whitespaces).isEmpty {
            if let match = next.range(of: "[0-9]+$",
                                      options: .regularExpression) {
                var stem = artName
                if let artMatch = artName.range(
                    of: "[0-9]+$", options: .regularExpression) {
                    stem = String(artName[..<artMatch.lowerBound])
                }
                artName = stem + String(next[match])
            } else {
                artName = bumped(artName)
            }
        }
        templateName = next
        copied = false
        // 批量结果汇总随完成页关闭作废，下一张按单图口径走。
        batchSummary = nil
        resultExportBaseName = nil
        currentBatchHistoryIds = []
        step = 0
    }

    func dismissError() { errorMessage = nil }

    // MARK: 忙碌 / 取消 / 后台任务 / 错误人话

    func cancelBusy() {
        if busyCancellable { currentProgress?.cancel() }
    }

    /// 领一个忙碌状态序号并显示遮罩；结束时传回序号，
    /// 不是当前归属就不动遮罩。
    private func beginBusy(_ message: String,
                           cancellable: Bool) -> Int {
        busyOwnerCounter += 1
        activeBusyOwner = busyOwnerCounter
        busyMessage = message
        busyCancellable = cancellable
        return busyOwnerCounter
    }

    private func endBusy(_ owner: Int) {
        guard activeBusyOwner == owner else { return }
        activeBusyOwner = 0
        busyMessage = nil
        busyCancellable = false
        currentProgress = nil
    }

    private func makeProgress() -> ProgressAdapter {
        let adapter = ProgressAdapter()
        adapter.onUpdate = { [weak self, weak adapter] text in
            Task { @MainActor in
                // 只更新当前操作自己的进度：旧操作的迟到回调
                // 不能把已结束的忙碌状态又顶起来。
                guard let self, self.currentProgress === adapter,
                      self.busyMessage != nil else { return }
                self.busyMessage = text
            }
        }
        currentProgress = adapter
        return adapter
    }

    /// 错误说人话：引擎/Zip/加解密/图片的中文错误原样显示，
    /// 用户主动取消返回 nil（不弹窗），磁盘满专门文案，
    /// 系统英文错误换中文兜底。
    private func friendlyMessage(for error: Error,
                                 fallback: String) -> String? {
        if let e = error as? MapArtEngine.EngineException {
            return e.message == "已取消" ? nil : e.message
        }
        if let e = error as? ZipArchive.ZipError {
            return e.message == "已取消" ? nil : e.message
        }
        if let e = error as? SaveCrypto.CryptoError { return e.message }
        if let e = error as? ImageProcessing.ImageError {
            return e.message
        }
        let nsError = error as NSError
        if nsError.domain == NSCocoaErrorDomain
            && nsError.code == NSFileWriteOutOfSpaceError {
            return "存储空间不足，清理一些空间再试"
        }
        return fallback
    }

    private func reportError(_ error: Error, fallback: String) {
        if let message = friendlyMessage(for: error, fallback: fallback) {
            errorMessage = message
        }
    }

    /// 切后台时给解压/导入多争取一点时间；系统真要回收就先
    /// 取消，让引擎有机会回滚，而不是被直接杀掉留半成品。
    private func beginBgTask(owner: Int) {
        endBgTask(owner: bgOwner)
        bgOwner = owner
        // 过期回调在主线程调用，assumeIsolated 安全。
        bgTask = UIApplication.shared.beginBackgroundTask(
            withName: "MapArtImport") { [weak self] in
            MainActor.assumeIsolated {
                self?.cancelBusy()
                if let self { self.endBgTask(owner: self.bgOwner) }
            }
        }
    }

    private func endBgTask(owner: Int) {
        guard bgOwner == owner else { return }
        bgOwner = 0
        if bgTask != .invalid {
            UIApplication.shared.endBackgroundTask(bgTask)
            bgTask = .invalid
        }
    }

    // MARK: 选存档：解压工作副本 + 三格式识别/解密 + 扫描
    //
    // 原存档不修改；sourceFileURL 只在从应用文件区打开时传
    // （直接注入目标），外部文件为 nil、只能另外导出。
    // 选错/取消/失败保留上一个选好的存档。

    /// 读入存档副本（消费式：url 无论成败都会被删）。
    /// archiveToLibrary 为 true 时先归档一份进「导入的存档」，
    /// 之后自研浏览器可再打开；归档失败不阻断读入。
    func pickSave(url: URL, archiveToLibrary: Bool = true,
                  sourceFileURL: URL? = nil) {
        guard busyMessage == nil else {
            try? FileManager.default.removeItem(at: url)
            errorMessage = "正在处理中，这个存档没读入，等它完成再选"
            return
        }
        let owner = beginBusy("正在解压存档…", cancellable: true)
        beginBgTask(owner: owner)
        let adapter = makeProgress()
        Task {
            do {
                let loaded = try await Task.detached(
                    priority: .userInitiated
                ) { () throws -> LoadedSave in
                    // asCopy 副本用完就删，别在容器里越积越多；
                    // 外部打开时自建的 opened- 目录也一并删。
                    defer {
                        try? FileManager.default.removeItem(at: url)
                        let parent = url.deletingLastPathComponent()
                        if parent.lastPathComponent.hasPrefix("opened-") {
                            try? FileManager.default.removeItem(at: parent)
                        }
                    }
                    let name = url.lastPathComponent
                    let size = Int64(AppFiles.fileSize(of: url) ?? 0)
                    // 每次解压到新目录：选错/取消时上一个选好的
                    // 存档还在。解压含安全上限/穿越/链接拒绝，
                    // 存档根须 db + level.dat 齐全（套 1-3 层认）。
                    let dest = AppFiles.freshWorkDirectory()
                    do {
                        try ZipArchive.unzip(
                            archive: url, to: dest,
                            progress: { stage, done, total in
                                adapter.onProgress(stage: stage,
                                                   done: done,
                                                   total: total)
                            },
                            isCancelled: { adapter.isCancelled() })
                        let (root, prefix) = try ZipArchive
                            .locateWorldRoot(in: dest)
                        // 自动分流（不看后缀）：网易加密
                        // 先在副本里解密（默认密钥/反推自定义密钥），
                        // 解密 zip / .mcworld 明文直接读；旧版 AES、
                        // 密钥识别不了、CURRENT 损坏都在这里报错。
                        let dbDir = root.appendingPathComponent(
                            "db", isDirectory: true)
                        let inspection = try SaveCrypto.inspect(
                            dbDir: dbDir, worldRoot: root)
                        let format: SaveFormat = inspection.encrypted
                            ? .neteaseEncrypted
                            : (name.lowercased().hasSuffix(".mcworld")
                               ? .mcworld : .decryptedZip)
                        if inspection.encrypted {
                            adapter.onProgress(
                                stage: "正在解密网易存档…",
                                done: 0, total: 0)
                            try SaveCrypto.decryptInPlace(
                                dbDir: dbDir, inspection: inspection,
                                isCancelled: { adapter.isCancelled() })
                        }
                        adapter.onProgress(stage: "正在扫描存档…",
                                           done: 0, total: 0)
                        let info = try MapArtEngine.scanDb(
                            dbDir: dbDir, progress: adapter)
                        // 打包预检数据先算好（整目录条目/总字节，
                        // 含存档根外兄弟文件，与打包范围一致）。
                        let packStats = ZipArchive.packStats(root: dest)
                        // 存档校验全部通过后才归档，坏存档不进文件区；
                        // 归档失败不阻断读入，但要明确提示。
                        var archiveFailed = false
                        if archiveToLibrary {
                            archiveFailed = !AppFiles.archiveCopy(
                                of: url, into: AppFiles.importedSaves)
                        }
                        return LoadedSave(
                            root: root, prefix: prefix, name: name,
                            size: size, info: info, dest: dest,
                            packEntries: packStats.entries,
                            packBytes: packStats.bytes,
                            format: format, key: inspection.key,
                            archiveFailed: archiveFailed)
                    } catch {
                        try? FileManager.default.removeItem(at: dest)
                        throw error
                    }
                }.value
                applyLoadedSave(loaded, sourceFileURL: sourceFileURL)
            } catch {
                reportError(
                    error,
                    fallback: "存档读取失败，换一个存档试试（原存档没有被修改）")
            }
            endBusy(owner)
            endBgTask(owner: owner)
        }
    }

    private func applyLoadedSave(_ loaded: LoadedSave,
                                 sourceFileURL: URL?) {
        let oldWorkDir = workDir
        worldRoot = loaded.root
        workDir = loaded.dest
        zipPrefix = loaded.prefix
        packEntryCount = loaded.packEntries
        packTotalBytes = loaded.packBytes
        templateNames = loaded.info.templateNames
        saveInfo = SaveSelection(name: loaded.name, format: loaded.format,
                                 fileSize: loaded.size,
                                 mapCount: loaded.info.mapCount)
        // 导出默认跟随导入格式，写回默认另外导出。
        currentHistoryId = nil
        exportFormat = loaded.format
        writeMode = .exportCopy
        outputFormat = nil
        cryptoKey = loaded.key
        // 只有应用文件区内的文件能直接注入；临时区文件过滤掉。
        self.sourceFileURL = sourceFileURL.flatMap {
            SaveCrypto.isInAppFiles($0, documents: AppFiles.documents)
                ? $0 : nil
        }
        backupAvailable = self.sourceFileURL.map {
            FileManager.default.fileExists(
                atPath: SaveCrypto.backupURL(for: $0).path)
        } ?? false
        // 换了存档：旧完成页/导出/pending 都作废，
        // 不能再拿旧导出保存（导出文件本身保留）。
        // 批量队列保留（图片与存档无关），批量 pending 是写进
        // 旧副本的，随旧副本一起作废。
        invalidateResult()
        clearPending()
        clearBatchPending()
        if loaded.archiveFailed {
            noticeMessage = "存档已打开，但没能归档到应用文件区；"
                + "下次还要从原位置打开它。"
        }
        if let oldWorkDir, oldWorkDir != loaded.dest {
            Task.detached(priority: .background) {
                try? FileManager.default.removeItem(at: oldWorkDir)
            }
        }
    }

    /// 从「文件」App 打开存档（onOpenURL）：先把外部文件复制进
    /// 容器（security scope + 大小校验，截断单独报错不冒充损坏），
    /// 再走正常流程；外部文件只能另外导出。
    func openExternalSave(url: URL) {
        copyAndPickSave(url: url, archiveToLibrary: true,
                        sourceFileURL: nil)
    }

    /// 从自研文件浏览器打开存档：复制临时副本再喂 pickSave
    /// （它会删传入副本），应用区原文件保留并记为注入目标。
    func openLibrarySave(url: URL) {
        copyAndPickSave(url: url, archiveToLibrary: false,
                        sourceFileURL: url)
    }

    private func copyAndPickSave(url: URL, archiveToLibrary: Bool,
                                 sourceFileURL: URL?) {
        guard busyMessage == nil else {
            errorMessage = "正在处理中，等它完成再打开新存档"
            return
        }
        step = 0
        let owner = beginBusy("正在读取存档…", cancellable: false)
        beginBgTask(owner: owner)
        Task {
            do {
                let copy = try await Self.copyToTemporary(
                    url, incompleteMessage: "存档拷贝不完整，重新选择这个存档再试")
                endBusy(owner)
                endBgTask(owner: owner)
                pickSave(url: copy, archiveToLibrary: archiveToLibrary,
                         sourceFileURL: sourceFileURL)
            } catch {
                reportError(error, fallback: "这个存档文件打不开，换一个试试")
                endBusy(owner)
                endBgTask(owner: owner)
            }
        }
    }

    /// 把外部/应用区文件复制到临时 opened- 目录并校验大小，
    /// 拷贝截断单独报错，不冒充文件损坏。
    private nonisolated static func copyToTemporary(
        _ url: URL, incompleteMessage: String) async throws -> URL {
        try await Task.detached(priority: .userInitiated) {
            () throws -> URL in
            let scoped = url.startAccessingSecurityScopedResource()
            defer {
                if scoped { url.stopAccessingSecurityScopedResource() }
            }
            let dir = FileManager.default.temporaryDirectory
                .appendingPathComponent("opened-\(UUID().uuidString)",
                                        isDirectory: true)
            try FileManager.default.createDirectory(
                at: dir, withIntermediateDirectories: true)
            let copy = dir.appendingPathComponent(url.lastPathComponent)
            let sourceSize = AppFiles.fileSize(of: url)
            try FileManager.default.copyItem(at: url, to: copy)
            if let sourceSize, AppFiles.fileSize(of: copy) != sourceSize {
                throw ZipArchive.ZipError(message: incompleteMessage)
            }
            return copy
        }.value
    }

    // MARK: 选图片（三来源：相册 / 文件 / 应用文件区）

    /// 相册已选好、正在读数据时调用：先占住忙碌状态防重复选择
    /// 竞态。忙碌中就不抢遮罩，读完会被拒绝并提示。
    func photoLoadStarted() {
        guard busyMessage == nil else { return }
        photoOp = beginBusy("正在读取图片…", cancellable: false)
    }

    func photoLoadFailed() {
        if let op = photoOp {
            endBusy(op)
            photoOp = nil
        }
        errorMessage = "这张图片读不出来，换一张试试"
    }

    /// 相册图片数据：归档一份进「导入的图片」+ 后台解码
    /// （长边上限 4096 降采样、EXIF 方向校正含镜像）。
    func loadImage(data: Data, name: String?) {
        let owner: Int
        if let op = photoOp {
            owner = op
            photoOp = nil
        } else if busyMessage == nil {
            owner = beginBusy("正在读取图片…", cancellable: false)
        } else {
            errorMessage = "正在处理中，这张图片没读入，等它完成再选"
            return
        }
        Task {
            do {
                let (image, archived) = try await Task.detached(
                    priority: .userInitiated) {
                    let decoded = try ImageProcessing.decode(data: data)
                    return (decoded, AppFiles.archiveImageData(data) != nil)
                }.value
                applyLoadedImage(image, name: name)
                if !archived {
                    noticeMessage = "图片已选好，但没能归档到应用文件区；"
                        + "下次还要重新选它。"
                }
            } catch {
                reportError(error, fallback: "这张图片读不出来，换一张试试")
            }
            endBusy(owner)
        }
    }

    /// 从文件选的图片（消费式：url 用完删除）：后台直接从文件
    /// 解码不整文件进内存，外部图归档进「导入的图片」。
    /// 失败时保留上一张图。
    func loadImageFile(url: URL, archiveToLibrary: Bool = true) {
        guard busyMessage == nil else {
            try? FileManager.default.removeItem(at: url)
            errorMessage = "正在处理中，这张图片没读入，等它完成再选"
            return
        }
        let owner = beginBusy("正在读取图片…", cancellable: false)
        let name = url.lastPathComponent
        let cap = max(2048, max(gridW, gridH) * 256)
        Task {
            do {
                let (image, archived) = try await Task.detached(
                    priority: .userInitiated) {
                    defer { try? FileManager.default.removeItem(at: url) }
                    let decoded = try ImageProcessing.decode(url: url, maxPixelSize: cap)
                    var ok = true
                    if archiveToLibrary {
                        ok = AppFiles.archiveCopy(
                            of: url, into: AppFiles.importedImages)
                    }
                    return (decoded, ok)
                }.value
                applyLoadedImage(image, name: name)
                if !archived {
                    noticeMessage = "图片已选好，但没能归档到应用文件区；"
                        + "下次还要重新选它。"
                }
            } catch {
                reportError(error, fallback: "这张图片读不出来，换一张试试")
            }
            endBusy(owner)
        }
    }

    /// 从自研文件浏览器打开图片：复制临时副本再喂 loadImageFile，
    /// 应用区原文件保留。
    func openLibraryImage(url: URL) {
        guard busyMessage == nil else {
            errorMessage = "正在处理中，等它完成再打开图片"
            return
        }
        let owner = beginBusy("正在读取图片…", cancellable: false)
        Task {
            do {
                let copy = try await Self.copyToTemporary(
                    url, incompleteMessage: "图片拷贝不完整，重新选择这张图片再试")
                endBusy(owner)
                loadImageFile(url: copy, archiveToLibrary: false)
            } catch {
                reportError(error, fallback: "这张图片读不出来，换一张试试")
                endBusy(owner)
            }
        }
    }

    private func applyLoadedImage(_ image: CGImage, name: String?) {
        // 换图后旧导入结果/导出标记全部作废，旧产物不可再保存。
        invalidateResult()
        sourceImage = image
        sourceGeneration += 1
        imageInfo = ImageSelection(name: name ?? "相册图片",
                                   width: image.width,
                                   height: image.height)
        // 换图后旧预览作废：算好之前不显示上一张图的拼图，
        // 也不许导入；预计清零（缩放回 100% 由 Views 按
        // imageLabel 变化处理）。
        processedImage = nil
        processedCG = nil
        previewReady = false
        estimate = -1
        // 按比例推荐尺寸（总块数约 16）：手动定过/套过预设收藏
        // 的尺寸不被换图自动推荐覆盖（对齐安卓 sizeManuallySet）。
        if !sizeManuallySet {
            let recommended = ImageProcessing.recommendedGrid(
                imageWidth: image.width, imageHeight: image.height)
            setGridProgrammatic(w: recommended.w, h: recommended.h)
        }
        refreshPreview()
    }

    /// 工具菜单「按图片比例推荐尺寸」：与选图时同一公式。
    func applyRecommendedGrid() {
        guard let image = sourceImage, busyMessage == nil else { return }
        // 显式点推荐可覆盖手动尺寸，并清手动标记，
        // 之后换图重新自动推荐。
        let recommended = ImageProcessing.recommendedGrid(
            imageWidth: image.width, imageHeight: image.height)
        setGridProgrammatic(w: recommended.w, h: recommended.h)
        setSizeManuallySet(false)
        refreshPreview()
    }

    /// 源图顺时针旋转 90°（图本身存反时用），墙面宽高跟着交换。
    /// 后台整转像素一一对应不插值，防连点；旋转途中换了图就
    /// 丢弃这次结果，失败重算预览恢复可导入。
    func rotateImage() {
        guard let src = sourceImage, !rotating,
              busyMessage == nil else { return }
        rotating = true
        // 旋转完成前旧预览不算数，禁止拿未旋转的图导入。
        previewReady = false
        let generation = sourceGeneration
        let w0 = gridW, h0 = gridH
        Task {
            let rotated = await Task.detached(priority: .userInitiated) {
                Self.rotate90(src)
            }.value
            rotating = false
            guard generation == sourceGeneration else { return }
            guard let rotated else {
                // 旋转失败源图没变：重算预览恢复可导入状态
                // （旋转途中用户可能改过宽高，不能直接把旧
                // 预览标为有效）。
                refreshPreview()
                errorMessage = "图片太大了，旋转时内存不够，换一张小一点的试试"
                return
            }
            invalidateResult()
            sourceImage = rotated
            sourceGeneration += 1
            if let imageInfo {
                self.imageInfo = ImageSelection(
                    name: imageInfo.name,
                    width: rotated.width, height: rotated.height)
            }
            // 旋转途中宽高没被改过才交换；改过保留用户值。
            if gridW == w0 && gridH == h0 {
                setGridProgrammatic(w: h0, h: w0)
            }
            refreshPreview()
        }
    }

    private nonisolated static func rotate90(_ src: CGImage) -> CGImage? {
        let sw = src.width, sh = src.height
        // 新图宽高互换；格式与图片引擎一致（RGBA 预乘）。
        guard let ctx = CGContext(
            data: nil, width: sh, height: sw,
            bitsPerComponent: 8, bytesPerRow: sh * 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
                | CGBitmapInfo.byteOrder32Big.rawValue)
        else { return nil }
        ctx.interpolationQuality = .none // 90° 整转不插值
        // 先翻成左上原点坐标系，再做顺时针映射
        // (x, y) -> (sh - y, x)：左上 -> 右上、右上 -> 右下。
        ctx.translateBy(x: 0, y: CGFloat(sw))
        ctx.scaleBy(x: 1, y: -1)
        ctx.concatenate(CGAffineTransform(a: 0, b: 1, c: -1, d: 0,
                                          tx: CGFloat(sh), ty: 0))
        ctx.draw(src, in: CGRect(x: 0, y: 0, width: sw, height: sh))
        return ctx.makeImage()
    }

    // MARK: 预览 + 预计增量（设置变化 150ms 防抖重算）

    private func schedulePreviewRefresh() {
        guard sourceImage != nil else { return }
        refreshPreview()
    }

    private var renameRefreshTask: Task<Void, Never>?
    /// 改名防抖重算预计增量：模板/画名进模板记录体积，
    /// 停打 600ms 才重算，不每键重算发烫。
    private func scheduleRenameEstimateRefresh() {
        guard sourceImage != nil else { return }
        renameRefreshTask?.cancel()
        renameRefreshTask = Task {
            try? await Task.sleep(nanoseconds: 600_000_000)
            guard !Task.isCancelled else { return }
            refreshPreview()
        }
    }

    func refreshPreview() {
        // 代际先 +1：没有源图时也要让在途的旧预览计算作废。
        refreshGeneration += 1
        let generation = refreshGeneration
        guard let src = sourceImage else {
            processedImage = nil
            processedCG = nil
            estimate = -1
            previewReady = false
            return
        }
        previewReady = false
        estimate = -1
        let w = gridW, h = gridH
        let adaptMode = adapt, border = borderChoice
        let quant = quantBits, backingMode = backing
        let preset = inventoryPresetOptions
        // 估算用真实模板名/画名（长中文名会让模板记录变大，
        // 用占位名会低估；改名本身不触发重算）。
        let tplName = normalizedTemplateName, art = effectiveArtName
        let cacheKey = "\(sourceGeneration)|\(w)|\(h)|\(adaptMode.rawValue)|\(border)"
        let cached = tilesCacheKey == cacheKey ? tilesCache : nil
        refreshTask?.cancel()
        refreshTask = Task {
            try? await Task.sleep(nanoseconds: 150_000_000)
            if Task.isCancelled { return }
            let computed = await Task.detached(
                priority: .userInitiated
            ) { () -> (processed: CGImage, preview: CGImage,
                        estimate: Int64, tiles: [[UInt8]])? in
                let borderColor: (r: UInt8, g: UInt8, b: UInt8)
                switch border {
                case 1: borderColor = (0, 0, 0)
                case 2: borderColor = (255, 255, 255)
                default:
                    borderColor = ImageProcessing.averageEdgeColor(src: src)
                }
                // 裁剪居中 / 留边填边色 / 拉伸变形，透明不预填
                // 底色，半透明切块时反预乘还原、全透明变黑。
                let processed: CGImage
                let tiles: [[UInt8]]
                if let cached {
                    processed = cached.processed
                    tiles = cached.tiles
                } else {
                    guard let made = ImageProcessing.process(
                        src: src, width: w, height: h,
                        adapt: adaptMode, borderColor: borderColor)
                    else { return nil }
                    processed = made
                    tiles = ImageProcessing.tiles(
                        of: processed, width: w, height: h)
                    if tiles.count != w * h { return nil }
                }
                let options = MapArtEngine.Options(
                    width: w, height: h, quantBits: quant,
                    templateName: tplName, artName: art,
                    backing: backingMode, inventoryPreset: preset)
                // 量化去重后逐块 deflate + 模板 + MANIFEST +
                // 预置约 4KB，显示再 ×1.15 留余量。
                let delta = MapArtEngine.estimateDelta(
                    tiles: tiles, options: options)
                // 预览显示量化后像素（与写入一致）；processed
                // 保留未量化拼图，导入时引擎自己量化。
                guard let preview = ImageProcessing.previewImage(
                    tiles: tiles, width: w, height: h, quantBits: quant)
                else { return nil }
                return (processed, preview,
                        Int64(Double(delta) * 1.15), tiles)
            }.value
            // 代际号丢弃过期结果，不拿旧图冒充当前设置。
            guard generation == refreshGeneration else { return }
            guard let computed else {
                processedImage = nil
                processedCG = nil
                estimate = -1
                previewReady = false
                errorMessage = "预览生成失败，换一张图片试试"
                return
            }
            tilesCacheKey = cacheKey
            tilesCache = (computed.processed, computed.tiles)
            processedCG = computed.processed
            processedImage = UIImage(cgImage: computed.preview)
            estimate = computed.estimate
            previewReady = true
        }
    }

    // MARK: 导入生成（引擎写入副本 + 打包；pending 只重打包）

    func doImport() {
        guard busyMessage == nil else { return }
        // 批量已写入只差打包时先重打包批量：单图导入打包会把
        // 批量成果一并带上、批量历史却没记，口径会乱。
        if hasBatchPendingPack {
            errorMessage = "上一批已经写入存档副本、只差打包，先点批量队列里的「重新打包（批量）」，再导入这一张。"
            return
        }
        // 连导第二次也要重新弹完成页；导出格式/写法重置为
        // 跟随本次导入格式 + 另外导出，清跨次残留。
        step = 0
        if let importFormat { exportFormat = importFormat }
        writeMode = .exportCopy
        restoredBackup = false
        guard !rotating else {
            errorMessage = "正在旋转图片，等一下再导入"
            return
        }
        guard let root = worldRoot else {
            errorMessage = "还差一步：先打开存档"
            return
        }
        guard sourceImage != nil else {
            errorMessage = "还差一步：先选择图片"
            return
        }
        guard let processed = processedCG, previewReady else {
            errorMessage = "预览还在计算，等一下再导入"
            return
        }
        if let nameError = templateNameError ?? artNameError
            ?? presetStructureNameError {
            errorMessage = nameError
            return
        }
        // 打包上限预检（选存档时算好的数据）：条目 >65535 或
        // 体积 ≥4GB 时 zip 写不下，导入前就报错，不写引擎、
        // 不进 pending 死循环。
        if packEntryCount > 65_535
            || packTotalBytes >= 4_294_967_295 {
            errorMessage = "这个存档太大了（文件数或体积超限），暂时打包不了，换个小一点的存档试试"
            return
        }
        let normalizedTemplate = normalizedTemplateName
        // pending：上次引擎已写入、只差打包，设置没改就只重新
        // 打包，撞名检查要放行（模板本来就是这次写进去的）。
        let key = currentImportKey
        let pending = pendingMatches ? pendingResult : nil
        if templateNameTaken && pending == nil {
            errorMessage = "存档里已经有模板「\(normalizedTemplate)」了，换个模板名再导入"
            return
        }
        // 快照本次设置：完成页与 pending 标识都以它为准，
        // 导入途中/之后改设置不串扰。
        let w = gridW, h = gridH, quant = quantBits
        let backingMode = backing, art = effectiveArtName
        let adaptMode = adapt, border = borderChoice
        let preset = inventoryPresetOptions
        let estimateSnapshot = estimate
        // 打包整个解压目录：存档根之外的兄弟文件/空文件夹也
        // 保留，不能只打存档根把 zip 里其他文件丢掉。
        let zipRoot = workDir ?? root
        let prefix = workDir == nil ? zipPrefix : ""
        let format = exportFormat
        let keySnapshot = cryptoKey
        let outName = plannedOutputName
        // 旧导出即将被清掉，不留失效路径/旧完成页状态。
        outputURL = nil
        outputFormat = nil
        exportMessage = nil
        exportError = nil
        injectedFormat = nil
        result = nil
        resultSnapshot = nil
        // 单图结果取代批量汇总（校验都过了才清，失败不误伤）。
        batchSummary = nil
        resultExportBaseName = nil
        currentBatchHistoryIds = []
        copied = false
        exportSaved = false
        shared = false
        let owner = beginBusy(
            pending == nil ? "正在导入…" : "正在打包新存档…",
            cancellable: true)
        beginBgTask(owner: owner)
        let adapter = makeProgress()
        Task {
            do {
                let (importResult, outURL) = try await Task.detached(
                    priority: .userInitiated
                ) { () throws -> (MapArtEngine.Result, URL) in
                    // 导出网易加密版先验明文 CURRENT/MANIFEST
                    // （引擎写入前）：验不过直接报错，不写引擎、
                    // 不进 pending 死循环。
                    if format.isEncrypted {
                        try SaveCrypto.validatePlainForEncryption(
                            dbDir: root.appendingPathComponent(
                                "db", isDirectory: true),
                            worldRoot: root)
                    }
                    // 打包前再核一遍实际目录（引擎写入前）：
                    // 超限抛普通错误，不产生 pending。
                    try ZipArchive.checkPackable(root: zipRoot,
                                                 prefix: prefix)
                    let importResult: MapArtEngine.Result
                    if let pending {
                        importResult = pending
                    } else {
                        let tiles = ImageProcessing.tiles(
                            of: processed, width: w, height: h)
                        guard tiles.count == w * h else {
                            throw ImageProcessing.ImageError(
                                message: "拼图生成失败，换一张图片试试")
                        }
                        let options = MapArtEngine.Options(
                            width: w, height: h, quantBits: quant,
                            templateName: normalizedTemplate,
                            artName: art, backing: backingMode,
                            inventoryPreset: preset)
                        // 量化去重/复用已有地图/新地图记录/结构
                        // 模板/背包预置/LevelDB 自校验回滚都在
                        // 引擎内，进度阶段：扫描/写入/校验。
                        importResult = try MapArtEngine.importTiles(
                            dbDir: root.appendingPathComponent("db"),
                            tiles: tiles, options: options,
                            progress: adapter)
                    }
                    do {
                        let out = try Self.packOutput(
                            zipRoot: zipRoot, prefix: prefix,
                            worldRoot: root, format: format,
                            key: keySnapshot, outName: outName,
                            adapter: adapter)
                        return (importResult, out)
                    } catch {
                        // 引擎已经写入副本了：单独标记并带回
                        // 结果留 pending，只差重新打包。
                        throw PendingPackFailure(
                            underlying: error, result: importResult)
                    }
                }.value
                result = importResult
                outputURL = outURL
                outputFormat = format
                copied = false
                exportSaved = false
                shared = false
                clearPending()
                resultSnapshot = ImportSnapshot(
                    artName: art, gridW: w, gridH: h,
                    backing: backingMode, estimate: estimateSnapshot)
                // 副本里已经有这个模板了：再导入一张时撞名
                // 检查要算上它。
                templateNames.insert(normalizedTemplate)
                // 导入历史：成功才写入（上限 50，见 recordImportHistory）
                recordImportHistory(entry: ImportHistoryEntry(
                    templateName: normalizedTemplate, artName: art,
                    gridW: w, gridH: h, quantBits: quant,
                    adaptRaw: adaptMode.rawValue, borderChoice: border,
                    backingIndex: backingMode == .quartz ? 1
                        : (backingMode == .none ? 2 : 0),
                    exportFormatRaw: format.rawValue,
                    outputPath: outURL.path,
                    outputName: outURL.lastPathComponent,
                    injectedFormatRaw: nil,
                    presetEnabled: preset.enabled,
                    presetBlockId: preset.blockId,
                    presetSlot: preset.slot, presetCount: preset.count,
                    presetStructureName: presetStructureName,
                    presetStructureFollowsTemplate:
                        presetStructureFollowsTemplate))
                step = 2
            } catch let failure as PendingPackFailure {
                templateNames.insert(normalizedTemplate)
                setPending(result: failure.result, key: key)
                let reason = Self.packFailureReason(failure.underlying)
                errorMessage = "地图画已经写入存档副本，但新存档没打包出来（\(reason)）。"
                    + "不要改设置，再点一次「导入生成」只会重新打包；"
                    + "改了设置或换了图，就换个模板名再导入（这次的也会一起带上），"
                    + "或重新选择原存档再来。"
            } catch {
                // 打包上限预检失败是确定性死路：清掉 pending，
                // 不让用户反复点导入重试同一失败。
                if let zipError = error as? ZipArchive.ZipError,
                   zipError.message.contains("太大了") {
                    clearPending()
                }
                reportError(error, fallback: "导入失败，原存档没有被修改")
            }
            endBusy(owner)
            endBgTask(owner: owner)
        }
    }

    // MARK: 打包 / 另外导出 / 直接注入 / 恢复备份

    /// 按格式打包工作副本到 Documents/导出（outURL 非空时打到
    /// 指定位置，注入与导出同名冲突时用临时区）。网易加密版：
    /// db 明文文件顶替成加密临时副本进包（密钥用导入时那把，
    /// 自定义密钥回加密仍是同一把；明文导入导出加密用默认
    /// 密钥），工作副本保持明文，换格式不用反复加解密。
    /// 同名先写临时 zip 成功才换名，失败/取消不毁上次导出；
    /// 不清历次导出（那是用户文件区的文件）。
    private nonisolated static func packOutput(
        zipRoot: URL, prefix: String, worldRoot: URL,
        format: SaveFormat, key: [UInt8]?, outName: String,
        adapter: ProgressAdapter, to outURL: URL? = nil
    ) throws -> URL {
        AppFiles.ensureDirectories()
        let out = outURL ?? AppFiles.exports
            .appendingPathComponent(outName)
        let dbDir = worldRoot.appendingPathComponent("db",
                                                     isDirectory: true)
        let fileOverride: ((String, URL) throws -> URL?)?
        if format.isEncrypted {
            // 加密前明文校验：已有加密/旧 AES 拦截防混合弄废、
            // CURRENT/MANIFEST/level.dat 合法、无可加密 db 报错。
            try SaveCrypto.validatePlainForEncryption(
                dbDir: dbDir, worldRoot: worldRoot)
            let encryptKey = key ?? SaveCrypto.defaultKey
            let dbPath = dbDir.resolvingSymlinksInPath()
                .standardizedFileURL.path
            fileOverride = { _, fileURL in
                // 只加密世界 db 的直接子文件，兄弟/嵌套不动；
                // *.log 明文永不加密（shouldEncryptDbFile 口径）。
                guard fileURL.deletingLastPathComponent()
                        .lastPathComponent == "db",
                      fileURL.deletingLastPathComponent()
                        .resolvingSymlinksInPath()
                        .standardizedFileURL.path == dbPath,
                      SaveCrypto.shouldEncryptDbFile(
                        name: fileURL.lastPathComponent)
                else { return nil }
                return try SaveCrypto.encryptedTempCopy(
                    of: fileURL, key: encryptKey)
            }
        } else {
            fileOverride = nil
        }
        try ZipArchive.zipDirectory(
            root: zipRoot, prefix: prefix, to: out,
            progress: { stage, done, total in
                adapter.onProgress(stage: stage, done: done, total: total)
            },
            isCancelled: { adapter.isCancelled() },
            fileOverride: fileOverride)
        return out
    }

    /// 保存/分享/注入前确保 outputURL 是当前选的导出格式：
    /// 格式没改且文件还在就直接用；改了格式（或文件被删）
    /// 先按新格式重新打包。completion 在主线程回调。
    func prepareOutput(completion: @escaping (Bool) -> Void) {
        if outputFormat == exportFormat, outputFileExists {
            completion(true)
            return
        }
        guard busyMessage == nil, result != nil,
              let root = worldRoot else {
            exportError = "导出文件不在了，重新导入一次再保存"
            completion(false)
            return
        }
        let zipRoot = workDir ?? root
        let prefix = workDir == nil ? zipPrefix : ""
        let format = exportFormat
        let key = cryptoKey
        let outName = plannedOutputName
        exportError = nil
        let owner = beginBusy("正在按\(format.exportLabel)打包…",
                              cancellable: true)
        beginBgTask(owner: owner)
        let adapter = makeProgress()
        Task {
            do {
                let out = try await Task.detached(
                    priority: .userInitiated) {
                    try Self.packOutput(
                        zipRoot: zipRoot, prefix: prefix,
                        worldRoot: root, format: format, key: key,
                        outName: outName, adapter: adapter)
                }.value
                outputURL = out
                outputFormat = format
                exportSaved = false
                shared = false
                updateCurrentHistoryFormat()
                endBusy(owner)
                endBgTask(owner: owner)
                completion(true)
            } catch {
                if let zip = error as? ZipArchive.ZipError,
                   zip.message == "已取消" {
                    exportError = "打包被取消了"
                } else {
                    exportError = friendlyMessage(
                        for: error, fallback: "打包失败，换个导出格式再试")
                }
                endBusy(owner)
                endBgTask(owner: owner)
                completion(false)
            }
        }
    }

    /// 直接注入（Views 已二次确认，文案须写明目标文件名、格式、
    /// 自动备份 .bak、校验原子替换失败回滚）：按当前导出格式
    /// 打包 → 新包临时校验 → 备份原文件 .bak（只留最近一份）
    /// → 原子替换；任步失败原文件原样，可取消。
    /// 外部文件 canInject 为 false，界面置灰、这里再拦一遍。
    func injectIntoSource() {
        guard busyMessage == nil else { return }
        guard let target = sourceFileURL, result != nil,
              let root = worldRoot else {
            exportError = "这个存档是从外部打开的，只能另外导出"
            return
        }
        let zipRoot = workDir ?? root
        let prefix = workDir == nil ? zipPrefix : ""
        let format = exportFormat
        let key = cryptoKey
        let outName = plannedOutputName
        exportError = nil
        exportMessage = nil
        let owner = beginBusy("正在注入到原存档…", cancellable: true)
        beginBgTask(owner: owner)
        let adapter = makeProgress()
        Task {
            do {
                let (out, backup) = try await Task.detached(
                    priority: .userInitiated
                ) { () throws -> (URL, URL) in
                    // 先打到临时 staging，注入成功后再落到
                    // 导出/plannedOutputName，不留 UUID 临时名；
                    // 与原文件同路径时 output 即原文件本身。
                    let exportsOut = AppFiles.exports
                        .appendingPathComponent(outName)
                    let staging = FileManager.default.temporaryDirectory
                        .appendingPathComponent(
                            "mapart-inject-\(UUID().uuidString)-\(outName)")
                    let packed = try Self.packOutput(
                        zipRoot: zipRoot, prefix: prefix,
                        worldRoot: root, format: format, key: key,
                        outName: outName, adapter: adapter, to: staging)
                    if adapter.isCancelled() {
                        try? FileManager.default.removeItem(at: packed)
                        throw ZipArchive.ZipError(message: "已取消")
                    }
                    let backup: URL
                    do {
                        backup = try SaveCrypto.inject(
                            produced: packed, into: target,
                            expectEncrypted: format.isEncrypted)
                    } catch {
                        try? FileManager.default.removeItem(at: packed)
                        throw error
                    }
                    let out: URL
                    if exportsOut.standardizedFileURL.path
                        == target.standardizedFileURL.path {
                        try? FileManager.default.removeItem(at: packed)
                        out = target
                    } else {
                        AppFiles.ensureDirectories()
                        if FileManager.default.fileExists(
                            atPath: exportsOut.path) {
                            _ = try? FileManager.default.replaceItemAt(
                                exportsOut, withItemAt: packed)
                            out = exportsOut
                        } else if (try? FileManager.default.moveItem(
                            at: packed, to: exportsOut)) != nil {
                            out = exportsOut
                        } else {
                            out = packed
                        }
                    }
                    return (out, backup)
                }.value
                outputURL = out
                outputFormat = format
                injectedFormat = format
                restoredBackup = false
                updateCurrentHistoryFormat()
                backupAvailable = true
                exportMessage = "已直接注入「\(target.lastPathComponent)」"
                    + "（\(format.exportLabel)），原文件备份在"
                    + "「\(backup.lastPathComponent)」，注入错了可恢复备份。"
                Haptics.success()
            } catch {
                if let zip = error as? ZipArchive.ZipError,
                   zip.message == "已取消" {
                    exportError = "注入被取消了，原存档没有被修改"
                } else {
                    exportError = friendlyMessage(
                        for: error,
                        fallback: "注入失败，原存档没有被修改，可另外导出")
                }
                backupAvailable = FileManager.default.fileExists(
                    atPath: SaveCrypto.backupURL(for: target).path)
            }
            endBusy(owner)
            endBgTask(owner: owner)
        }
    }

    /// 恢复备份（Views 已二次确认）：.bak 校验后原子写回原
    /// 文件，.bak 保留可再恢复；不可取消，失败原文件未改。
    func restoreBackup() {
        guard busyMessage == nil else { return }
        guard let target = sourceFileURL else {
            exportError = "这个存档是从外部打开的，没有可恢复的备份"
            return
        }
        exportError = nil
        exportMessage = nil
        let owner = beginBusy("正在恢复备份…", cancellable: false)
        beginBgTask(owner: owner)
        Task {
            do {
                try await Task.detached(priority: .userInitiated) {
                    try SaveCrypto.restoreBackup(for: target)
                }.value
                injectedFormat = nil
                restoredBackup = true
                updateCurrentHistoryFormat()
                backupAvailable = true
                exportMessage = "已用备份恢复「\(target.lastPathComponent)」，"
                    + "备份文件还保留着。"
                Haptics.success()
            } catch {
                exportError = friendlyMessage(
                    for: error, fallback: "恢复备份失败，原文件没有被修改")
            }
            endBusy(owner)
            endBgTask(owner: owner)
        }
    }

    /// 自研浏览器「保存副本」成功后回调：标记已保存
    /// （按钮文案变「已保存副本（可再保存）」）。
    func markSavedToLibrary() {
        exportSaved = true
    }

    /// 复制实际写入的模板名（不是输入框里可能改过的原文）；
    /// 无结果不复制、更不冒充已复制。
    func copyTemplateName() {
        // 批量结果复制全部成功模板名（一行一个）。
        if let summary = batchSummary, summary.successCount > 0,
           result != nil {
            UIPasteboard.general.string = summary.successEntries
                .compactMap(\.templateName).joined(separator: "\n")
            copied = true
            noticeMessage = "已复制全部 \(summary.successCount) 个模板名"
            Haptics.success()
            return
        }
        // 未导入时复制输入框里的模板名（界面注明），
        // 已导入复制实际写入的名字。
        UIPasteboard.general.string = result?.templateName
            ?? normalizedTemplateName
        copied = true
        noticeMessage = result == nil
            ? "已复制输入的模板名（还没导入）" : "已复制模板名"
        Haptics.success()
    }

    // MARK: 系统选择器入口（Views 关掉自己的 sheet 后再调，
    // 防叠与排队重试在 PickerPresenter）

    /// 从文件 App 打开存档。返回 false 表示没弹出来（已报错）。
    @discardableResult
    func presentSaveFilePicker() -> Bool {
        guard busyMessage == nil else {
            errorMessage = "正在处理中，等它完成再打开新存档"
            return false
        }
        let presented = PickerPresenter.presentSavePicker(
            onPick: { [weak self] url in self?.pickSave(url: url) })
        if !presented { errorMessage = "选择器没打开，稍后再试一次" }
        return presented
    }

    /// 从相册选择图片（无相册权限弹窗，取消无提示）。
    @discardableResult
    func presentPhotoPicker() -> Bool {
        guard busyMessage == nil else {
            errorMessage = "正在处理中，等它完成再选图片"
            return false
        }
        let presented = PickerPresenter.presentPhotoPicker(
            onData: { [weak self] data in
                self?.loadImage(data: data, name: nil)
            },
            onError: { [weak self] in self?.photoLoadFailed() },
            onStarted: { [weak self] in self?.photoLoadStarted() })
        if !presented { errorMessage = "选择器没打开，稍后再试一次" }
        return presented
    }

    /// 从文件选择图片。
    @discardableResult
    func presentImageFilePicker() -> Bool {
        guard busyMessage == nil else {
            errorMessage = "正在处理中，等它完成再选图片"
            return false
        }
        let presented = PickerPresenter.presentImageFilePicker(
            onPick: { [weak self] url in self?.loadImageFile(url: url) })
        if !presented { errorMessage = "选择器没打开，稍后再试一次" }
        return presented
    }

    /// 保存副本到文件 App（先按当前格式 prepareOutput，
    /// 真保存成功才置 exportSaved）。
    func presentExportToFiles() {
        prepareOutput { [weak self] success in
            guard let self, success, let out = self.outputURL else {
                return
            }
            let presented = PickerPresenter.presentExport(
                url: out,
                onSaved: { self.exportSaved = true })
            if !presented {
                self.exportError = "选择器没打开，稍后再试一次"
            }
        }
    }

    /// 分享新存档（先 prepareOutput，真分享出去才置 shared）。
    func presentShareSheet() {
        prepareOutput { [weak self] success in
            guard let self, success, let out = self.outputURL else {
                return
            }
            let presented = PickerPresenter.presentShare(
                url: out, text: self.usageInstructionsText,
                onShared: { self.shared = true })
            if !presented {
                self.exportError = "分享面板没打开，稍后再试一次"
            }
        }
    }

    // MARK: 批量队列（添加多张图片 / 逐张导入 / 只打包一次）
    //
    // 口径（与安卓同）：上限 20；共用点「批量导入生成」那一刻的
    // 拼图设置快照（宽高/画质/适配/边色/背板/背包预置）；每图
    // 画名取文件名去扩展名清洗、模板名 mapart:<画名>，与存档
    // 已有及队列内撞名自动 -2/-3；背包预置结构名跟随时随各
    // 模板，手填时同样加后缀防撞；逐张顺序处理（解码→拼图→
    // 切块→引擎写同一副本），单张失败记原因继续，取消停剩余
    // 标已取消；成功 ≥1 只打包一次（导出基底：成功多张
    // 「批量N张」、只成功一张用该画名）；全失败不打包、错误
    // 清单呈现、失败项留队列可重试；成功项移出队列；打包失败
    // 进批量 pending，只重打包不重复写引擎（单图 pending 不动，
    // 两者互相拦截推进，免得打包把对方成果带上却没记历史）。

    private func clearBatchPending() {
        batchPending = nil
        hasBatchPendingPack = false
    }

    /// 打包失败原因人话（单图/批量 pending 共用）。
    private nonisolated static func packFailureReason(
        _ error: Error) -> String {
        if let zipError = error as? ZipArchive.ZipError {
            return zipError.message == "已取消"
                ? "打包被取消了" : zipError.message
        }
        let nsError = error as NSError
        if nsError.domain == NSCocoaErrorDomain
            && nsError.code == NSFileWriteOutOfSpaceError {
            return "存储空间不足"
        }
        return "打包失败"
    }

    private nonisolated static func batchStagingDirectory() -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("mapart-batch-queue",
                                    isDirectory: true)
    }

    /// 把一批候选图暂存进队列：超上限截断、暂存/读图失败都
    /// 计数明说，不静默丢。stage(index, dest) 把第 index 张写到
    /// 暂存位置（文件复制 / 相册数据落盘）；extraFailed 是选择
    /// 器阶段已读不出来的张数，一并明说。
    private func stageBatchItems(
        names: [String], extraFailed: Int,
        stage: (Int, URL) throws -> Void) {
        guard !names.isEmpty || extraFailed > 0 else { return }
        let accepted = min(batchQueueRemainingCapacity, names.count)
        let dropped = names.count - accepted
        var added = 0
        var failed = extraFailed
        let dir = Self.batchStagingDirectory()
        try? FileManager.default.createDirectory(
            at: dir, withIntermediateDirectories: true)
        for index in 0..<accepted {
            let name = names[index]
            let ext = (name as NSString).pathExtension
            let dest = dir.appendingPathComponent(
                ext.isEmpty ? UUID().uuidString
                    : "\(UUID().uuidString).\(ext)")
            do {
                try stage(index, dest)
                batchQueue.append(BatchQueueItem(
                    id: UUID(), fileName: name, fileURL: dest))
                added += 1
            } catch {
                try? FileManager.default.removeItem(at: dest)
                failed += 1
            }
        }
        var parts: [String] = []
        if added > 0 {
            parts.append("已加入批量队列 \(added) 张"
                + "（队列 \(batchQueue.count)/\(Self.batchQueueLimit)）")
        }
        if dropped > 0 {
            parts.append("超出上限 \(Self.batchQueueLimit) 张的 "
                + "\(dropped) 张没加入")
        }
        if failed > 0 {
            parts.append("\(failed) 张读不出来没加入")
        }
        if dropped > 0 || failed > 0 || added == 0 {
            errorMessage = parts.joined(separator: "；") + "。"
        } else {
            noticeMessage = parts.joined(separator: "；")
        }
    }

    /// 文件多选入队（消费式：urls 无论成败都会被删）。
    func enqueueBatchFiles(_ urls: [URL]) {
        defer {
            for url in urls {
                try? FileManager.default.removeItem(at: url)
            }
        }
        guard busyMessage == nil else {
            errorMessage = "正在处理中，这些图片没加入队列，等它完成再添加"
            return
        }
        stageBatchItems(names: urls.map(\.lastPathComponent),
                        extraFailed: 0) { index, dest in
            try FileManager.default.copyItem(at: urls[index], to: dest)
        }
    }

    /// 相册多选入队（读图忙碌由 photoLoadStarted 占，这里还）。
    func enqueueBatchPhotos(
        _ photos: [(data: Data, name: String)], failedCount: Int) {
        let owner = photoOp
        photoOp = nil
        defer { if let owner { endBusy(owner) } }
        guard owner != nil || busyMessage == nil else {
            errorMessage = "正在处理中，这些图片没加入队列，等它完成再添加"
            return
        }
        stageBatchItems(names: photos.map { $0.name },
                        extraFailed: failedCount) { index, dest in
            try photos[index].data.write(to: dest, options: .atomic)
        }
    }

    func batchPhotoLoadFailed() {
        if let op = photoOp {
            endBusy(op)
            photoOp = nil
        }
        errorMessage = "这些图片读不出来，换几张试试"
    }

    /// 队列单删 / 清空（忙碌时禁用，界面同步置灰）。
    func removeBatchItem(_ item: BatchQueueItem) {
        guard busyMessage == nil else { return }
        batchQueue.removeAll { $0.id == item.id }
        try? FileManager.default.removeItem(at: item.fileURL)
    }

    func clearBatchQueue() {
        guard busyMessage == nil else { return }
        for item in batchQueue {
            try? FileManager.default.removeItem(at: item.fileURL)
        }
        batchQueue = []
    }

    private func setBatchStatus(_ id: UUID,
                                _ status: BatchItemStatus) {
        if let index = batchQueue.firstIndex(where: { $0.id == id }) {
            batchQueue[index].status = status
        }
    }

    /// 从相册多选添加（selectionLimit = 上限 - 当前队列数）。
    @discardableResult
    func presentBatchPhotoPicker() -> Bool {
        guard busyMessage == nil else {
            errorMessage = "正在处理中，等它完成再添加图片"
            return false
        }
        guard batchQueueRemainingCapacity > 0 else {
            errorMessage = "批量队列已满（\(Self.batchQueueLimit) 张），"
                + "先导入或删掉几张再添加。"
            return false
        }
        let presented = PickerPresenter.presentBatchPhotoPicker(
            limit: batchQueueRemainingCapacity,
            onItems: { [weak self] items, failed in
                self?.enqueueBatchPhotos(items, failedCount: failed)
            },
            onError: { [weak self] in self?.batchPhotoLoadFailed() },
            onStarted: { [weak self] in self?.photoLoadStarted() })
        if !presented { errorMessage = "选择器没打开，稍后再试一次" }
        return presented
    }

    /// 从文件多选添加（allowsMultipleSelection，超限截断明说）。
    @discardableResult
    func presentBatchImageFilePicker() -> Bool {
        guard busyMessage == nil else {
            errorMessage = "正在处理中，等它完成再添加图片"
            return false
        }
        guard batchQueueRemainingCapacity > 0 else {
            errorMessage = "批量队列已满（\(Self.batchQueueLimit) 张），"
                + "先导入或删掉几张再添加。"
            return false
        }
        let presented = PickerPresenter.presentBatchImageFilePicker(
            onPick: { [weak self] urls in
                self?.enqueueBatchFiles(urls)
            })
        if !presented { errorMessage = "选择器没打开，稍后再试一次" }
        return presented
    }

    /// 进度前缀包装：第 i/N 张「画名」· 引擎阶段文案。
    private func installBatchProgress(_ adapter: ProgressAdapter,
                                      label: BatchProgressLabel) {
        adapter.onUpdate = { [weak self, weak adapter] text in
            let prefix = label.value
            Task { @MainActor in
                guard let self, self.currentProgress === adapter,
                      self.busyMessage != nil else { return }
                self.busyMessage = prefix.isEmpty
                    ? text : "\(prefix) · \(text)"
            }
        }
    }

    /// 批量导入生成（N 张）：需已打开存档，逐张顺序处理，
    /// 成功 ≥1 只打包一次。
    func doBatchImport() {
        guard busyMessage == nil else { return }
        if hasBatchPendingPack {
            errorMessage = "上一批已经写入存档副本、只差打包，先点「重新打包（批量）」，不会重复写入。"
            return
        }
        if hasPendingPack {
            errorMessage = "上一张已经写入存档副本、只差打包，先点「导入生成」只重新打包，再批量导入。"
            return
        }
        guard !rotating else {
            errorMessage = "正在旋转图片，等一下再批量导入"
            return
        }
        guard let root = worldRoot else {
            errorMessage = "还差一步：先打开存档"
            return
        }
        guard !batchQueue.isEmpty else {
            errorMessage = "批量队列是空的，先添加多张图片"
            return
        }
        if let nameError = presetStructureNameError {
            errorMessage = nameError
            return
        }
        if packEntryCount > 65_535
            || packTotalBytes >= 4_294_967_295 {
            errorMessage = "这个存档太大了（文件数或体积超限），暂时打包不了，换个小一点的存档试试"
            return
        }
        step = 0
        if let importFormat { exportFormat = importFormat }
        writeMode = .exportCopy
        restoredBackup = false
        // 共用设置快照定格。
        let settings = BatchSettings(
            gridW: gridW, gridH: gridH, quantBits: quantBits,
            adapt: adapt, borderChoice: borderChoice,
            backing: backing, presetEnabled: presetEnabled,
            presetBlockId: presetBlockId, presetSlot: presetSlot,
            presetCount: presetCount,
            presetStructureName: presetStructureName,
            presetFollowsTemplate: presetStructureFollowsTemplate)
        // 逐项规划画名/模板名/结构名：与存档已有及队列内撞名
        // 自动 -2/-3；结构名跟随时传空（引擎用各模板名），
        // 手填时同样加后缀防撞。
        var taken = templateNames
        var usedStructureNames: Set<String> = []
        var planned: [PlannedBatchItem] = []
        for item in batchQueue {
            let base = MapArtNaming.batchArtName(
                fileName: item.fileName)
            let art = MapArtNaming.uniquifiedBatchArtName(
                base: base, takenTemplates: taken)
            let template = "mapart:\(art)"
            taken.insert(template)
            let handName = settings.presetStructureName
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let structureName: String
            if settings.presetFollowsTemplate || handName.isEmpty {
                structureName = ""
            } else {
                structureName = MapArtNaming.uniquifiedStructureName(
                    base: handName,
                    taken: taken.union(usedStructureNames))
                usedStructureNames.insert(structureName)
            }
            planned.append(PlannedBatchItem(
                item: item, artName: art, templateName: template,
                structureName: structureName))
        }
        for plan in planned { setBatchStatus(plan.item.id, .pending) }
        // 旧结果作废（与单图导入同口径）。
        outputURL = nil
        outputFormat = nil
        exportMessage = nil
        exportError = nil
        injectedFormat = nil
        result = nil
        resultSnapshot = nil
        batchSummary = nil
        resultExportBaseName = nil
        currentBatchHistoryIds = []
        copied = false
        exportSaved = false
        shared = false
        let zipRoot = workDir ?? root
        let prefix = workDir == nil ? zipPrefix : ""
        let format = exportFormat
        let keySnapshot = cryptoKey
        let owner = beginBusy(
            "批量导入生成（\(planned.count) 张）…", cancellable: true)
        beginBgTask(owner: owner)
        let adapter = makeProgress()
        let label = BatchProgressLabel()
        installBatchProgress(adapter, label: label)
        Task {
            await runBatchImport(
                planned: planned, settings: settings, root: root,
                zipRoot: zipRoot, prefix: prefix, format: format,
                keySnapshot: keySnapshot, adapter: adapter,
                label: label)
            endBusy(owner)
            endBgTask(owner: owner)
        }
    }

    private func runBatchImport(
        planned: [PlannedBatchItem], settings: BatchSettings,
        root: URL, zipRoot: URL, prefix: String,
        format: SaveFormat, keySnapshot: [UInt8]?,
        adapter: ProgressAdapter, label: BatchProgressLabel) async {
        // 写入前预检（与单图同）：加密导出先验明文、打包上限
        // 先核实际目录；不过整批不写、队列保持待处理。
        do {
            try await Task.detached(priority: .userInitiated) {
                if format.isEncrypted {
                    try SaveCrypto.validatePlainForEncryption(
                        dbDir: root.appendingPathComponent(
                            "db", isDirectory: true),
                        worldRoot: root)
                }
                try ZipArchive.checkPackable(root: zipRoot,
                                             prefix: prefix)
            }.value
        } catch {
            reportError(error,
                        fallback: "批量导入失败，原存档没有被修改")
            return
        }
        let w = settings.gridW, h = settings.gridH
        let quant = settings.quantBits
        let adaptMode = settings.adapt
        let borderChoice = settings.borderChoice
        let backingMode = settings.backing
        let presetEnabled = settings.presetEnabled
        let presetBlockId = settings.presetBlockId
        let presetSlot = settings.presetSlot
        let presetCount = settings.presetCount
        let cap = max(2048, max(w, h) * 256)
        var entries: [BatchResultEntry] = []
        var written: [BatchWrittenItem] = []
        var cancelled = false
        for (index, plan) in planned.enumerated() {
            if adapter.isCancelled() { cancelled = true }
            if cancelled {
                setBatchStatus(plan.item.id, .cancelled)
                entries.append(BatchResultEntry(
                    id: plan.item.id, fileName: plan.item.fileName,
                    artName: plan.artName, templateName: nil,
                    failureReason: "已取消"))
                continue
            }
            setBatchStatus(plan.item.id, .processing)
            label.value = "第 \(index + 1)/\(planned.count) 张"
                + "「\(plan.artName)」"
            busyMessage = label.value + " 正在处理…"
            let fileURL = plan.item.fileURL
            let artName = plan.artName
            let templateName = plan.templateName
            let structureName = plan.structureName
            do {
                let itemResult = try await Task.detached(
                    priority: .userInitiated
                ) { () throws -> MapArtEngine.Result in
                    // 同单图链：解码（降采样+EXIF 校正）→拼图
                    // （裁剪/留边边色/拉伸）→切块→引擎写副本。
                    let decoded = try ImageProcessing.decode(
                        url: fileURL, maxPixelSize: cap)
                    let borderColor: (r: UInt8, g: UInt8, b: UInt8)
                    switch borderChoice {
                    case 1: borderColor = (0, 0, 0)
                    case 2: borderColor = (255, 255, 255)
                    default:
                        borderColor = ImageProcessing
                            .averageEdgeColor(src: decoded)
                    }
                    guard let processed = ImageProcessing.process(
                        src: decoded, width: w, height: h,
                        adapt: adaptMode, borderColor: borderColor)
                    else {
                        throw ImageProcessing.ImageError(
                            message: "拼图生成失败，换一张图片试试")
                    }
                    let tiles = ImageProcessing.tiles(
                        of: processed, width: w, height: h)
                    guard tiles.count == w * h else {
                        throw ImageProcessing.ImageError(
                            message: "拼图生成失败，换一张图片试试")
                    }
                    let preset = MapArtEngine.InventoryPreset(
                        enabled: presetEnabled, blockId: presetBlockId,
                        slot: presetSlot, count: presetCount,
                        structureName: structureName)
                    let options = MapArtEngine.Options(
                        width: w, height: h, quantBits: quant,
                        templateName: templateName, artName: artName,
                        backing: backingMode,
                        inventoryPreset: preset)
                    return try MapArtEngine.importTiles(
                        dbDir: root.appendingPathComponent("db"),
                        tiles: tiles, options: options,
                        progress: adapter)
                }.value
                templateNames.insert(templateName)
                setBatchStatus(plan.item.id, .succeeded)
                written.append(BatchWrittenItem(
                    itemId: plan.item.id, artName: artName,
                    templateName: templateName,
                    structureName: structureName, result: itemResult))
                entries.append(BatchResultEntry(
                    id: plan.item.id, fileName: plan.item.fileName,
                    artName: artName, templateName: templateName,
                    failureReason: nil))
            } catch {
                // friendlyMessage 为 nil 是用户取消：本张标已取消，
                // 剩余一并停；其余失败记原因继续下一张。
                if let message = friendlyMessage(
                    for: error, fallback: "导入失败") {
                    setBatchStatus(plan.item.id, .failed(message))
                    entries.append(BatchResultEntry(
                        id: plan.item.id,
                        fileName: plan.item.fileName,
                        artName: artName, templateName: nil,
                        failureReason: message))
                } else {
                    cancelled = true
                    setBatchStatus(plan.item.id, .cancelled)
                    entries.append(BatchResultEntry(
                        id: plan.item.id,
                        fileName: plan.item.fileName,
                        artName: artName, templateName: nil,
                        failureReason: "已取消"))
                }
            }
        }
        let summary = BatchResultSummary(entries: entries)
        batchSummary = summary
        // 成功项移出队列（暂存文件删掉），失败/已取消留队列重试。
        let successIds = Set(written.map(\.itemId))
        for item in batchQueue where successIds.contains(item.id) {
            try? FileManager.default.removeItem(at: item.fileURL)
        }
        batchQueue.removeAll { successIds.contains($0.id) }
        guard !written.isEmpty else {
            // 全失败/全取消：不打包，错误清单呈现。
            errorMessage = Self.batchAllFailedMessage(summary)
            return
        }
        // 导出基底：成功多张「批量N张」，只成功一张用该画名。
        let exportBase = written.count > 1
            ? "批量\(written.count)张" : written[0].artName
        let aggregate = MapArtEngine.Result(
            dbDeltaBytes: written.reduce(0) {
                $0 + $1.result.dbDeltaBytes
            },
            newMapCount: written.reduce(0) {
                $0 + $1.result.newMapCount
            },
            reusedMapCount: written.reduce(0) {
                $0 + $1.result.reusedMapCount
            },
            templateName: written[0].templateName,
            inventoryPreset: written[written.count - 1]
                .result.inventoryPreset)
        let snapshot = ImportSnapshot(
            artName: written[0].artName, gridW: w, gridH: h,
            backing: backingMode, estimate: -1)
        let drafts = written.map { item in
            ImportHistoryEntry(
                templateName: item.templateName, artName: item.artName,
                gridW: w, gridH: h, quantBits: quant,
                adaptRaw: adaptMode.rawValue,
                borderChoice: borderChoice,
                backingIndex: backingMode == .quartz ? 1
                    : (backingMode == .none ? 2 : 0),
                exportFormatRaw: format.rawValue, outputPath: nil,
                outputName: "", injectedFormatRaw: nil,
                presetEnabled: presetEnabled,
                presetBlockId: presetBlockId, presetSlot: presetSlot,
                presetCount: presetCount,
                presetStructureName: settings.presetFollowsTemplate
                    ? settings.presetStructureName : item.structureName,
                presetStructureFollowsTemplate:
                    settings.presetFollowsTemplate)
        }
        let pending = BatchPendingPack(
            summary: summary, aggregate: aggregate,
            snapshot: snapshot, exportBaseName: exportBase,
            historyDrafts: drafts)
        resultExportBaseName = exportBase
        // 只打包一次。打包用新进度适配器：逐张阶段的取消不能
        // 连带把成功成果的打包也取消掉；打包本身仍可取消，
        // 取消/失败进批量 pending 只重打包。
        label.value = "批量打包（成功 \(written.count) 张）"
        busyMessage = "正在打包新存档（成功 \(written.count) 张）…"
        let packAdapter = makeProgress()
        installBatchProgress(packAdapter, label: label)
        let outName = format.outputFileName(
            base: MapArtNaming.sanitizeFileBase(exportBase))
        do {
            let out = try await Task.detached(
                priority: .userInitiated) {
                try Self.packOutput(
                    zipRoot: zipRoot, prefix: prefix,
                    worldRoot: root, format: format,
                    key: keySnapshot, outName: outName,
                    adapter: packAdapter)
            }.value
            finalizeBatchPack(pending, outURL: out, format: format)
        } catch {
            batchPending = pending
            hasBatchPendingPack = true
            let failedNote = summary.failureCount > 0
                ? "失败的 \(summary.failureCount) 张还在队列里可重试；"
                : ""
            errorMessage = "批量已写入 \(written.count) 张，但新存档没打包出来"
                + "（\(Self.packFailureReason(error))）。"
                + failedNote
                + "点批量队列里的「重新打包（批量）」只重新打包，不会重复写入。"
        }
    }

    /// 全失败错误清单（前 5 项 + 总数，详情在队列每项状态）。
    private nonisolated static func batchAllFailedMessage(
        _ summary: BatchResultSummary) -> String {
        var lines = ["批量导入没有成功的（共 \(summary.entries.count) 张），"
            + "没有打包。失败项还在队列里，改好后可重试："]
        for entry in summary.failureEntries.prefix(5) {
            lines.append("「\(entry.artName)」："
                + (entry.failureReason ?? "失败"))
        }
        if summary.failureCount > 5 {
            lines.append("等共 \(summary.failureCount) 张失败，"
                + "详情看批量队列每项状态。")
        }
        return lines.joined(separator: "\n")
    }

    /// 批量 pending 只重打包：不重复写引擎。
    func repackBatch() {
        guard busyMessage == nil else { return }
        guard let pending = batchPending, let root = worldRoot else {
            errorMessage = "没有待重新打包的批量结果"
            return
        }
        step = 0
        writeMode = .exportCopy
        restoredBackup = false
        let zipRoot = workDir ?? root
        let prefix = workDir == nil ? zipPrefix : ""
        let format = exportFormat
        let keySnapshot = cryptoKey
        // 导出名用 pending 的批量基底（期间换图会清当前结果
        // 基底，不能拿 plannedOutputName 冒充）。
        let outName = format.outputFileName(
            base: MapArtNaming.sanitizeFileBase(pending.exportBaseName))
        let owner = beginBusy(
            "正在打包新存档（批量成功 \(pending.summary.successCount) 张）…",
            cancellable: true)
        beginBgTask(owner: owner)
        let adapter = makeProgress()
        let label = BatchProgressLabel()
        label.value = "批量打包（成功 \(pending.summary.successCount) 张）"
        installBatchProgress(adapter, label: label)
        Task {
            do {
                let out = try await Task.detached(
                    priority: .userInitiated) {
                    try Self.packOutput(
                        zipRoot: zipRoot, prefix: prefix,
                        worldRoot: root, format: format,
                        key: keySnapshot, outName: outName,
                        adapter: adapter)
                }.value
                finalizeBatchPack(pending, outURL: out, format: format)
            } catch {
                errorMessage = "批量成果还在存档副本里，但新存档没打包出来"
                    + "（\(Self.packFailureReason(error))）。"
                    + "再点「重新打包（批量）」只重新打包，不会重复写入。"
            }
            endBusy(owner)
            endBgTask(owner: owner)
        }
    }

    /// 批量打包成功收尾：聚合结果进完成页、每张成功各记一条
    /// 历史（上限 50）、成功 X·失败 Y 清单在 batchSummary。
    private func finalizeBatchPack(_ pending: BatchPendingPack,
                                   outURL: URL, format: SaveFormat) {
        result = pending.aggregate
        outputURL = outURL
        outputFormat = format
        resultSnapshot = pending.snapshot
        batchSummary = pending.summary
        resultExportBaseName = pending.exportBaseName
        clearBatchPending()
        copied = false
        exportSaved = false
        shared = false
        var drafts = pending.historyDrafts
        for index in drafts.indices {
            drafts[index].exportFormatRaw = format.rawValue
            drafts[index].outputPath = outURL.path
            drafts[index].outputName = outURL.lastPathComponent
        }
        // 倒序插入：历史列表里本批顺序与队列一致。
        for draft in drafts.reversed() {
            recordImportHistory(entry: draft, makeCurrent: false)
        }
        currentBatchHistoryIds = drafts.map(\.id)
        currentHistoryId = drafts.last?.id
        step = 2
    }

    // MARK: 重置 / 清空

    /// 重置拼图设置：尺寸/画质/适配/边色/背板/双命名/背包预置
    /// 回默认，已选存档和图片不动并重算预览。
    func resetSettings() {
        guard busyMessage == nil else { return }
        // 重置清手动标记；拼图预设收藏与导入历史不删。
        setSizeManuallySet(false)
        // 有图按图片比例推荐尺寸，无图回 4×4。
        if let image = sourceImage {
            let recommended = ImageProcessing.recommendedGrid(
                imageWidth: image.width, imageHeight: image.height)
            setGridProgrammatic(w: recommended.w, h: recommended.h)
        } else {
            setGridProgrammatic(w: 4, h: 4)
        }
        quantBits = 5
        adapt = .crop
        borderChoice = 0
        backing = .smoothStone
        templateName = "mapart:海报1"
        artName = "海报1"
        presetEnabled = false
        presetBlockId = "minecraft:structure_block"
        presetSlot = 0
        presetCount = 1
        presetStructureName = ""
        presetStructureFollowsTemplate = true
        refreshPreview()
    }

    /// 清空已选存档与图片：设置和命名保留，结果/pending/导出
    /// 引用作废，不删 Documents/导出文件，删工作副本目录。
    func clearSelectedFiles() {
        guard busyMessage == nil else { return }
        let oldWorkDir = workDir
        worldRoot = nil
        workDir = nil
        zipPrefix = ""
        packEntryCount = 0
        packTotalBytes = 0
        templateNames = []
        saveInfo = nil
        currentHistoryId = nil
        exportFormat = .decryptedZip
        writeMode = .exportCopy
        outputFormat = nil
        exportMessage = nil
        exportError = nil
        injectedFormat = nil
        restoredBackup = false
        backupAvailable = false
        cryptoKey = nil
        sourceFileURL = nil
        sourceImage = nil
        sourceGeneration += 1
        imageInfo = nil
        processedImage = nil
        processedCG = nil
        previewReady = false
        estimate = -1
        result = nil
        outputURL = nil
        resultSnapshot = nil
        copied = false
        exportSaved = false
        shared = false
        clearPending()
        // 批量队列/pending/汇总一并清（暂存文件删掉）。
        clearBatchPending()
        batchSummary = nil
        resultExportBaseName = nil
        currentBatchHistoryIds = []
        for item in batchQueue {
            try? FileManager.default.removeItem(at: item.fileURL)
        }
        batchQueue = []
        step = 0
        refreshPreview()
        if let oldWorkDir {
            Task.detached(priority: .background) {
                try? FileManager.default.removeItem(at: oldWorkDir)
            }
        }
    }

    /// 清空项目（Views 已二次确认）：回到初始状态，
    /// 原存档不动。忙碌时报错不执行。
    func clearProject() {
        guard busyMessage == nil else {
            errorMessage = "正在处理中，等它完成再清空项目"
            return
        }
        clearSelectedFiles()
        resetSettings()
    }
}
