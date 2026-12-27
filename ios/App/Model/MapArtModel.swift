import SwiftUI
import PhotosUI
import UniformTypeIdentifiers
import UIKit
import CryptoKit

// MARK: - 状态模型

@MainActor
final class MapArtModel: ObservableObject {
    @Published var step = 0
    @Published var busyMessage: String?
    /// 当前忙碌操作能不能取消（读图/复制文件不能，取消按钮就不出现，
    /// 免得点了没反应）。
    @Published var busyCancellable = false
    @Published var errorMessage: String?
    /// 预览图与当前设置是否一致：设置刚改完、预览还在算时为 false，
    /// 这段时间禁止导入，免得拿旧预览图配新宽高导错。
    @Published var previewReady = false

    // ① 选存档 / 选图片
    @Published var saveLabel: String?
    @Published var imageLabel: String?
    /// 导入格式（按 db 魔数自动识别）：网易加密 / 解密 zip / .mcworld。
    @Published var importFormat: SaveFormat?
    /// 完成页导出格式三选一，默认跟随导入格式，可改选后重新打包。
    @Published var exportFormat: SaveFormat = .decryptedZip
    /// 写到哪里：默认另外导出；直接注入仅应用文件区内文件可选。
    @Published var writeMode: SaveWriteMode = .exportCopy
    /// 当前 outputURL 实际打包的格式（与 exportFormat 不同要重新打包）。
    @Published var outputFormat: SaveFormat?
    /// 完成页内联反馈（弹窗打开时根 alert 弹不出来，导出/注入结果放这里）。
    @Published var exportMessage: String?
    @Published var exportError: String?
    @Published var injected = false
    /// 原存档旁有没有 .bak 备份（恢复备份入口据此显示）。
    @Published var backupAvailable = false
    /// 网易加密存档的密钥（默认或反推的自定义密钥），回加密用同一把；
    /// 明文导入时为 nil，导出加密版用默认密钥。
    private var cryptoKey: [UInt8]?
    /// 应用文件区内的原存档文件（从自研浏览器打开时才有）；
    /// 外部文件（系统选择器/文件 App）为 nil，只能另外导出。
    private var sourceFileURL: URL?

    var canInject: Bool { sourceFileURL != nil }
    var injectTargetName: String? { sourceFileURL?.lastPathComponent }
    /// 按当前导出格式将要生成的文件名（完成页预览用）。
    var plannedOutputName: String {
        exportFormat.outputFileName(base: Self.sanitizeFileBase(saveName))
    }
    @Published var sourceImage: CGImage?
    /// 图片名单独存：拼在 imageLabel 里靠分隔符切分，文件名带「 · 」会切错。
    private var imageName: String?
    /// 源图代际：换图/旋转就 +1。pending 导入标识和旋转结果丢弃都靠它。
    private var sourceGeneration = 0
    @Published private(set) var rotating = false
    private var worldRoot: URL?
    /// 当前存档副本所在的解压目录（每次选存档一个新目录，
    /// 选错/取消不毁掉上一个选好的）。
    private var workDir: URL?
    private var zipPrefix = ""
    private var saveName = ""
    private(set) var templateNames: Set<String> = []

    init() {
        loadPersistedSettings()
        // v0.2.1 闪退修复：启动路径不做同步文件 IO，全部移后台
        Task.detached(priority: .background) {
            AppFiles.ensureDirectories()
            AppFiles.migrateLegacyExports()
        }
        // 清掉上次运行留下的解压副本（本次的还没建，不会误删）。
        guard let base = FileManager.default.urls(
            for: .applicationSupportDirectory, in: .userDomainMask).first else { return }
        let workBase = base.appendingPathComponent("MapArtImport/work", isDirectory: true)
        guard let stale = try? FileManager.default.contentsOfDirectory(
            at: workBase, includingPropertiesForKeys: nil) else { return }
        Task.detached(priority: .background) {
            for url in stale { try? FileManager.default.removeItem(at: url) }
        }
    }

    // ② 设置拼图（持久化：进程被系统回收/杀掉后重开，设置与命名还在；
    // 已选存档/图片不恢复——解压副本会被清掉，重新选一次即可，
    // 导入过的副本都在应用文件区里）
    @Published var gridW = 4 { didSet { persistSettings() } }
    @Published var gridH = 4 { didSet { persistSettings() } }
    @Published var quantBits = 5 { didSet { persistSettings() } }
    @Published var adapt: AdaptMode = .crop { didSet { persistSettings() } }
    @Published var borderChoice = 0 { didSet { persistSettings() } } // 0 平均色 1 黑 2 白
    @Published var backing: MapArtEngine.Backing = .smoothStone {
        didSet { persistSettings() }
    }
    @Published var templateName = "mapart:海报1" { didSet { persistSettings() } }
    @Published var artName = "海报1" { didSet { persistSettings() } }

    // 背包预置方块（与 MC 音乐工坊同款，默认关）：导入时把隐藏
    // 方块替换塞进玩家背包指定格。开关/方块/格子/数量/结构名
    // 是否跟随模板名都持久化；结构名跟随时默认填本次模板名，
    // 手改输入框自动切到不跟随，重新打开「跟随模板名」恢复。
    @Published var presetEnabled = false { didSet { persistSettings() } }
    @Published var presetBlockId = "minecraft:structure_block" {
        didSet { persistSettings() }
    }
    @Published var presetSlot = 0 { didSet { persistSettings() } }
    @Published var presetCount = 1 { didSet { persistSettings() } }
    @Published var presetStructureName = "" {
        didSet { persistSettings() }
    }
    @Published var presetStructureFollowsTemplate = true {
        didSet { persistSettings() }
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

    private var backingIndex: Int {
        switch backing {
        case .smoothStone: return 0
        case .quartz: return 1
        case .none: return 2
        }
    }

    private func persistSettings() {
        let defaults = UserDefaults.standard
        defaults.set(gridW, forKey: "mapart.gridW")
        defaults.set(gridH, forKey: "mapart.gridH")
        defaults.set(quantBits, forKey: "mapart.quantBits")
        defaults.set(adapt.rawValue, forKey: "mapart.adapt")
        defaults.set(borderChoice, forKey: "mapart.borderChoice")
        defaults.set(backingIndex, forKey: "mapart.backing")
        defaults.set(templateName, forKey: "mapart.templateName")
        defaults.set(artName, forKey: "mapart.artName")
        defaults.set(presetEnabled, forKey: "mapart.presetEnabled")
        defaults.set(presetBlockId, forKey: "mapart.presetBlockId")
        defaults.set(presetSlot, forKey: "mapart.presetSlot")
        defaults.set(presetCount, forKey: "mapart.presetCount")
        defaults.set(presetStructureName,
                     forKey: "mapart.presetStructureName")
        defaults.set(presetStructureFollowsTemplate,
                     forKey: "mapart.presetStructureFollowsTemplate")
    }

    /// 读回上次设置，逐项夹回合法范围（默认值被改坏也不崩、不越界）。
    private func loadPersistedSettings() {
        let defaults = UserDefaults.standard
        // 预置项先全部读进局部变量再赋值：赋值触发的 persistSettings
        // 会整表回写，不能让还没读的项被默认值覆盖。
        let savedPresetEnabled =
            defaults.object(forKey: "mapart.presetEnabled") as? Bool
        let savedPresetBlockId =
            defaults.string(forKey: "mapart.presetBlockId")
        let savedPresetSlot =
            defaults.object(forKey: "mapart.presetSlot") as? Int
        let savedPresetCount =
            defaults.object(forKey: "mapart.presetCount") as? Int
        let savedPresetStructureName =
            defaults.string(forKey: "mapart.presetStructureName")
        let savedPresetFollows = defaults.object(
            forKey: "mapart.presetStructureFollowsTemplate") as? Bool
        if defaults.object(forKey: "mapart.gridW") != nil {
            gridW = min(16, max(1, defaults.integer(forKey: "mapart.gridW")))
        }
        if defaults.object(forKey: "mapart.gridH") != nil {
            gridH = min(16, max(1, defaults.integer(forKey: "mapart.gridH")))
        }
        let quant = defaults.integer(forKey: "mapart.quantBits")
        if [8, 5, 4].contains(quant) { quantBits = quant }
        if let restoredAdapt = AdaptMode(rawValue: defaults.integer(forKey: "mapart.adapt")),
           defaults.object(forKey: "mapart.adapt") != nil {
            adapt = restoredAdapt
        }
        let border = defaults.integer(forKey: "mapart.borderChoice")
        if (0...2).contains(border), defaults.object(forKey: "mapart.borderChoice") != nil {
            borderChoice = border
        }
        if defaults.object(forKey: "mapart.backing") != nil {
            switch defaults.integer(forKey: "mapart.backing") {
            case 1: backing = .quartz
            case 2: backing = .none
            default: backing = .smoothStone
            }
        }
        if let name = defaults.string(forKey: "mapart.templateName"),
           !name.isEmpty, name.count <= 128 {
            templateName = name
        }
        if let name = defaults.string(forKey: "mapart.artName"), name.count <= 128 {
            artName = name
        }
        if let savedPresetEnabled {
            presetEnabled = savedPresetEnabled
        }
        if let savedPresetBlockId,
           MapArtEngine.InventoryPreset.hiddenBlocks.contains(
               where: { $0.id == savedPresetBlockId }) {
            presetBlockId = savedPresetBlockId
        }
        if let savedPresetSlot {
            presetSlot = min(35, max(0, savedPresetSlot))
        }
        if let savedPresetCount {
            presetCount = min(64, max(1, savedPresetCount))
        }
        if let savedPresetStructureName,
           savedPresetStructureName.count <= 256 {
            presetStructureName = savedPresetStructureName
        }
        if let savedPresetFollows {
            presetStructureFollowsTemplate = savedPresetFollows
        }
    }
    @Published var processedImage: UIImage?
    @Published var estimate: Int64 = -1
    private var processedCG: CGImage?

    // ③ 完成
    @Published var result: MapArtEngine.Result?
    @Published var outputURL: URL?
    @Published var copied = false
    @Published var exportSaved = false
    @Published var shared = false
    /// 完成页快照：显示导入那一刻的设置，不跟之后改的设置走（照安卓）。
    @Published var resultArtName = ""
    @Published var resultGridW = 0
    @Published var resultGridH = 0
    @Published var resultBacking: MapArtEngine.Backing = .smoothStone
    /// 导入那一刻的预计增量，完成页与实际增量对照显示。
    @Published var resultEstimate: Int64 = -1
    /// 引擎已写入副本、但打包失败时留着：设置没改再点导入只重新打包，
    /// 不重复写模板、也不用换模板名（照安卓 pendingResult/pendingKey）。
    private var pendingResult: MapArtEngine.Result?
    private var pendingKey: String?

    private var currentProgress: ProgressAdapter?
    private var refreshTask: Task<Void, Never>?
    private var refreshGeneration = 0
    private var bgTask: UIBackgroundTaskIdentifier = .invalid
    /// 忙碌状态归属：每个操作领一个序号，只有自己能结束自己的忙碌状态。
    /// 旧操作的迟到回调不能把新操作的忙碌遮罩清掉（照安卓 activeOp）。
    private var busyOwnerCounter = 0
    private var activeBusyOwner = 0
    private var bgOwner = 0
    /// 相册读图操作序号：photoLoadStarted 领、loadImage/photoLoadFailed 还。
    private var photoOp: Int?

    /// 版本号读 Bundle（project.yml MARKETING_VERSION），界面不写死。
    static var appVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString")
            as? String ?? "2.0.1"
    }

    var canProceed: Bool { worldRoot != nil && sourceImage != nil && busyMessage == nil }

    /// 导出文件还在不在：保存/分享按钮据此置灰（文件可能被用户在
    /// 文件 App / 浏览器里删掉，outputURL 非空不等于文件还在）。
    var outputFileExists: Bool {
        guard let outputURL else { return false }
        return FileManager.default.fileExists(atPath: outputURL.path)
    }

    /// 选存档时算好的打包预检数据（条目数含文件夹 / 未压缩总字节）：
    /// 导入前先查，超限直接报错，不写引擎、不进 pending 死循环。
    private var packEntryCount = 0
    private var packTotalBytes: Int64 = 0

    // MARK: 双命名校验与规范化

    /// 规范化后的模板名：去首尾空白、命名空间转小写。撞名检查、导入、
    /// 复制都用这个，不用输入框原文。
    var normalizedTemplateName: String {
        let trimmed = templateName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let colon = trimmed.firstIndex(of: ":") else { return trimmed }
        return trimmed[..<colon].lowercased() + ":"
            + String(trimmed[trimmed.index(after: colon)...])
    }

    // 命名校验：模板名/地图画名均 ≤128（按 Unicode 码点计，与安卓口径一致；
    // Swift .count 按字素簇计，组合字符会少算），统一拒绝 * ? " < > | 与
    // 控制符（C0 0x00-0x1F、DEL 0x7F、C1 0x80-0x9F）。
    private static func hasControlScalar(_ text: String) -> Bool {
        text.unicodeScalars.contains {
            $0.value < 0x20 || $0.value == 0x7F || (0x80...0x9F).contains($0.value)
        }
    }

    var templateNameError: String? {
        let trimmed = templateName.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return "模板名不能为空" }
        if trimmed.contains("：") { return "冒号要用英文冒号 :，比如 mapart:海报1" }
        if trimmed.unicodeScalars.count > 128 { return "模板名太长了，控制在 128 个字以内" }
        let parts = trimmed.split(separator: ":", omittingEmptySubsequences: false)
        if parts.count != 2 { return "模板名要带命名空间，比如 mapart:海报1" }
        let namespace = String(parts[0])
        let name = String(parts[1])
        if namespace.isEmpty || name.isEmpty {
            return "冒号前后都不能为空，比如 mapart:海报1"
        }
        if !namespace.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber
            || $0 == "_" || $0 == "-" || $0 == ".") }) {
            return "冒号前只能用英文字母、数字和 _ . -，比如 mapart:海报1"
        }
        if name.contains(where: { $0.isWhitespace || "\\:*?\"<>|".contains($0) })
            || Self.hasControlScalar(name) {
            return "模板名不能有空格和 \\ : * ? \" < > | 这些符号"
        }
        if name.hasPrefix("/") || name.hasSuffix("/") || name.contains("//") {
            return "模板名里的斜杠位置不对"
        }
        return nil
    }

    var artNameError: String? {
        let trimmed = artName.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.unicodeScalars.count > 128 { return "地图画名称太长了，控制在 128 个字以内" }
        if trimmed.contains(where: { "*?\"<>|".contains($0) })
            || Self.hasControlScalar(trimmed) {
            return "地图画名称里不能有 * ? \" < > | 和控制字符"
        }
        return nil // 空名允许，引擎会用模板名冒号后的部分
    }

    /// 预置结构名校验：只在开启预置+结构方块+手填时查（跟随时
    /// 就是模板名，模板名校验已覆盖）；手填为空允许，引擎兜底
    /// 用模板名。规则与模板名一致，填错进游戏加载不到。
    var presetStructureNameError: String? {
        guard presetEnabled,
              presetBlockId == "minecraft:structure_block",
              !presetStructureFollowsTemplate else { return nil }
        let trimmed = presetStructureName.trimmingCharacters(
            in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return nil }
        if trimmed.contains("：") {
            return "结构名冒号要用英文冒号 :，比如 mapart:海报1"
        }
        if trimmed.unicodeScalars.count > 128 {
            return "结构名太长了，控制在 128 个字以内"
        }
        let parts = trimmed.split(separator: ":",
                                  omittingEmptySubsequences: false)
        if parts.count != 2 {
            return "结构名要带命名空间，比如 mapart:海报1"
        }
        let namespace = String(parts[0])
        let name = String(parts[1])
        if namespace.isEmpty || name.isEmpty {
            return "结构名冒号前后都不能为空，比如 mapart:海报1"
        }
        if !namespace.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber
            || $0 == "_" || $0 == "-" || $0 == ".") }) {
            return "结构名冒号前只能用英文字母、数字和 _ . -"
        }
        if name.contains(where: { $0.isWhitespace
            || "\\:*?\"<>|".contains($0) })
            || Self.hasControlScalar(name) {
            return "结构名不能有空格和 \\ : * ? \" < > | 这些符号"
        }
        if name.hasPrefix("/") || name.hasSuffix("/") || name.contains("//") {
            return "结构名里的斜杠位置不对"
        }
        return nil
    }

    var templateNameTaken: Bool {
        let target = normalizedTemplateName
        return templateNames.contains { existing in
            guard let colon = existing.firstIndex(of: ":") else {
                return existing == target
            }
            let normalized = existing[..<colon].lowercased() + ":"
                + String(existing[existing.index(after: colon)...])
            return normalized == target
        }
    }

    /// 实际写入的地图画名（空名时与引擎的兜底一致）。
    var effectiveArtName: String {
        let trimmed = artName.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty { return trimmed }
        let template = normalizedTemplateName
        if let colon = template.firstIndex(of: ":") {
            return String(template[template.index(after: colon)...])
        }
        return template
    }

    /// 当前设置对应的导入标识：pending 打包恢复靠它判断设置改没改。
    /// 拼图由源图代际+宽高+适配+边色唯一决定，不用比图片对象本身。
    var currentImportKey: String {
        // 背包预置也进标识：引擎已写入但打包失败时改了预置，
        // 不能只重新打包冒充新设置（预置没写进副本）。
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

    func cancelBusy() {
        if busyCancellable { currentProgress?.cancel() }
    }

    /// 领一个忙碌状态序号并显示遮罩；结束时传回序号，
    /// 不是当前归属就不动遮罩（防旧操作迟到回调清掉新操作的忙碌状态）。
    private func beginBusy(_ message: String, cancellable: Bool) -> Int {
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
    }

    private func makeProgress() -> ProgressAdapter {
        let adapter = ProgressAdapter()
        adapter.onUpdate = { [weak self, weak adapter] text in
            Task { @MainActor in
                // 只更新当前操作自己的进度：旧操作的迟到回调不能把
                // 已结束的忙碌状态又顶起来，也不能盖新操作的文案。
                guard let self, self.currentProgress === adapter,
                      self.busyMessage != nil else { return }
                self.busyMessage = text
            }
        }
        currentProgress = adapter
        return adapter
    }

    /// 报错说人话：自己抛的中文错误原样显示，用户主动取消不弹窗，
    /// 系统错误（英文）换成中文兜底文案。
    private func reportError(_ error: Error, fallback: String) {
        if let e = error as? MapArtEngine.EngineException {
            if e.message != "已取消" { errorMessage = e.message }
            return
        }
        if let e = error as? ZipArchive.ZipError {
            if e.message != "已取消" { errorMessage = e.message }
            return
        }
        if let e = error as? SaveCrypto.CryptoError {
            errorMessage = e.message
            return
        }
        if let e = error as? ImageProcessing.ImageError {
            errorMessage = e.message
            return
        }
        let nsError = error as NSError
        if nsError.domain == NSCocoaErrorDomain
            && nsError.code == NSFileWriteOutOfSpaceError {
            errorMessage = "存储空间不足，清理一些空间再试"
            return
        }
        errorMessage = fallback
    }

    // 切后台时给解压/导入多争取一点时间；系统真要回收就先取消，
    // 让引擎有机会回滚，而不是被直接杀掉留半成品。
    private func beginBgTask(owner: Int) {
        endBgTask(owner: bgOwner)
        bgOwner = owner
        // 过期回调在主线程调用，assumeIsolated 安全。
        bgTask = UIApplication.shared.beginBackgroundTask(withName: "MapArtImport") {
            [weak self] in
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

    // MARK: 选存档：解压到副本 + 按 db 魔数识别格式（网易加密自动解密）
    // + 扫描地图记录数。原存档不修改；sourceFileURL 只在从应用文件区
    // 打开时传（直接注入的目标），外部文件为 nil、只能另外导出。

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
                let (root, prefix, name, size, info, dest, packStats, format, key) = try await Task.detached(priority: .userInitiated) {
                    // UIDocumentPicker asCopy 给的是 App 容器内的副本，
                    // 无需 security scope，原存档也不会被修改。
                    // 副本用完就删，别在容器里越积越多；外部打开时自建的
                    // opened- 目录也一并删，别留空目录。
                    defer {
                        try? FileManager.default.removeItem(at: url)
                        let parent = url.deletingLastPathComponent()
                        if parent.lastPathComponent.hasPrefix("opened-") {
                            try? FileManager.default.removeItem(at: parent)
                        }
                    }
                    let name = url.lastPathComponent
                    let size = (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0
                    // 外部导入的存档副本存进应用文件区，之后自研浏览器能再打开；
                    // 从应用区打开时传 false（喂的是临时副本，不重复存）。
                    if archiveToLibrary {
                        AppFiles.archiveCopy(of: url, into: AppFiles.importedSaves)
                    }
                    // 每次解压到新目录：选错/取消时上一个选好的存档还在。
                    let dest = try Self.freshWorkDirectory()
                    do {
                        try ZipArchive.unzip(archive: url, to: dest,
                                             progress: { stage, done, total in
                                                 adapter.onProgress(stage: stage, done: done, total: total)
                                             },
                                             isCancelled: { adapter.isCancelled() })
                        let (root, prefix) = try ZipArchive.locateWorldRoot(in: dest)
                        // 按 db 魔数自动分流（不看后缀）：网易加密先在副本里
                        // 解密（默认密钥/自定义密钥反推，SaveCrypto），
                        // 解密 zip / .mcworld 明文直接读。旧版 AES、密钥
                        // 识别不了、CURRENT 损坏都在这里明确报错。
                        let dbDir = root.appendingPathComponent(
                            "db", isDirectory: true)
                        let inspection = try SaveCrypto.inspect(
                            dbDir: dbDir, worldRoot: root)
                        let format: SaveFormat = inspection.encrypted
                            ? .neteaseEncrypted
                            : (name.lowercased().hasSuffix(".mcworld")
                               ? .mcworld : .decryptedZip)
                        if inspection.encrypted {
                            await MainActor.run {
                                self.busyMessage = "正在解密网易存档…"
                            }
                            try SaveCrypto.decryptInPlace(
                                dbDir: dbDir, inspection: inspection,
                                isCancelled: { adapter.isCancelled() })
                        }
                        await MainActor.run { self.busyMessage = "正在扫描存档…" }
                        let info = try MapArtEngine.scanDb(
                            dbDir: dbDir, progress: adapter)
                        // 打包预检数据先算好（整目录条目数/总字节，含存档根外
                        // 兄弟文件，与打包范围一致）：导入前查超限直接报错。
                        let packStats = ZipArchive.packStats(root: dest)
                        return (root, prefix, name, Int64(size), info, dest,
                                packStats, format, inspection.key)
                    } catch {
                        try? FileManager.default.removeItem(at: dest)
                        throw error
                    }
                }.value
                let oldWorkDir = workDir
                worldRoot = root
                workDir = dest
                zipPrefix = prefix
                saveName = name
                packEntryCount = packStats.entries
                packTotalBytes = packStats.bytes
                templateNames = info.templateNames
                // 格式状态：导出默认跟随导入格式，写回默认另外导出。
                importFormat = format
                exportFormat = format
                writeMode = .exportCopy
                outputFormat = nil
                cryptoKey = key
                // 只有应用文件区内的文件能直接注入；外部文件置灰。
                self.sourceFileURL = sourceFileURL.flatMap {
                    SaveCrypto.isInAppFiles($0, documents: AppFiles.documents)
                        ? $0 : nil
                }
                backupAvailable = self.sourceFileURL.map {
                    FileManager.default.fileExists(
                        atPath: SaveCrypto.backupURL(for: $0).path)
                } ?? false
                exportMessage = nil
                exportError = nil
                injected = false
                // 换了存档：旧完成页/导出/pending 都作废，不能再拿旧导出保存。
                result = nil
                outputURL = nil
                copied = false
                exportSaved = false
                shared = false
                pendingResult = nil
                pendingKey = nil
                saveLabel = "\(name) · \(format.importLabel)"
                    + "\(format.isEncrypted ? "（已自动解密）" : "")"
                    + " · \(fmtBytes(size)) · 地图记录 \(info.mapCount) 条"
                if let oldWorkDir, oldWorkDir != dest {
                    Task.detached(priority: .background) {
                        try? FileManager.default.removeItem(at: oldWorkDir)
                    }
                }
            } catch {
                // 失败/取消保留上一个选好的存档，不清空。
                reportError(error, fallback: "存档读取失败，换一个存档试试（原存档没有被修改）")
            }
            endBusy(owner)
            endBgTask(owner: owner)
        }
    }

    /// 从「文件」App 打开存档（声明了文档类型就要真能打开）：
    /// 先把外部文件复制进容器，再走正常选存档流程。
    func openExternalSave(url: URL) {
        copyAndPickSave(url: url, archiveToLibrary: true)
    }

    /// 从自研文件浏览器（应用文件区）打开存档：先复制一份临时副本再喂
    /// pickSave（它会删掉传入的副本），应用区原文件不能被删。
    /// 原文件路径记为直接注入目标（临时区文件不在应用文件区内，
    /// pickSave 里会过滤掉、注入置灰）。
    func openLibrarySave(url: URL) {
        copyAndPickSave(url: url, archiveToLibrary: false,
                        sourceFileURL: url)
    }

    private func copyAndPickSave(url: URL, archiveToLibrary: Bool,
                                 sourceFileURL: URL? = nil) {
        guard busyMessage == nil else {
            errorMessage = "正在处理中，等它完成再打开新存档"
            return
        }
        step = 0
        let owner = beginBusy("正在读取存档…", cancellable: false)
        beginBgTask(owner: owner)
        Task {
            do {
                let copy = try await Task.detached(priority: .userInitiated) { () throws -> URL in
                    let scoped = url.startAccessingSecurityScopedResource()
                    defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                    let dir = FileManager.default.temporaryDirectory
                        .appendingPathComponent("opened-\(UUID().uuidString)", isDirectory: true)
                    try FileManager.default.createDirectory(
                        at: dir, withIntermediateDirectories: true)
                    let copy = dir.appendingPathComponent(url.lastPathComponent)
                    let sourceSize = (try? url.resourceValues(
                        forKeys: [.fileSizeKey]))?.fileSize
                    try FileManager.default.copyItem(at: url, to: copy)
                    // 拷贝后校验大小再进解压校验：拷贝截断单独报，
                    // 不冒充存档损坏。
                    let copiedSize = (try? copy.resourceValues(
                        forKeys: [.fileSizeKey]))?.fileSize
                    if let sourceSize, copiedSize != sourceSize {
                        throw ZipArchive.ZipError(message: "存档拷贝不完整，重新选择这个存档再试")
                    }
                    return copy
                }.value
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

    private nonisolated static func freshWorkDirectory() throws -> URL {
        let base = try FileManager.default.url(for: .applicationSupportDirectory,
                                               in: .userDomainMask,
                                               appropriateFor: nil, create: true)
        return base.appendingPathComponent(
            "MapArtImport/work/\(UUID().uuidString)", isDirectory: true)
    }

    // MARK: 选图片

    /// 相册已选好、正在读数据时调用：先占住忙碌状态防重复选择竞态。
    /// 忙碌中（比如外部打开存档插进来）就不抢遮罩，读完会被拒绝并提示。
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
                let image = try await Task.detached(priority: .userInitiated) {
                    // 相册导入的图也存一份进应用文件区，浏览器里能再打开。
                    AppFiles.archiveImageData(data)
                    return try ImageProcessing.decode(data: data)
                }.value
                applyLoadedImage(image, name: name)
            } catch {
                reportError(error, fallback: "这张图片读不出来，换一张试试")
            }
            endBusy(owner)
        }
    }

    /// 从文件选的图片：后台直接从文件解码，不在主线程整文件读进内存；
    /// asCopy 副本用完删除。失败时保留上一张图。
    func loadImageFile(url: URL, archiveToLibrary: Bool = true) {
        guard busyMessage == nil else {
            try? FileManager.default.removeItem(at: url)
            errorMessage = "正在处理中，这张图片没读入，等它完成再选"
            return
        }
        let owner = beginBusy("正在读取图片…", cancellable: false)
        let name = url.lastPathComponent
        Task {
            do {
                let image = try await Task.detached(priority: .userInitiated) {
                    defer { try? FileManager.default.removeItem(at: url) }
                    if archiveToLibrary {
                        AppFiles.archiveCopy(of: url, into: AppFiles.importedImages)
                    }
                    return try ImageProcessing.decode(url: url)
                }.value
                applyLoadedImage(image, name: name)
            } catch {
                reportError(error, fallback: "这张图片读不出来，换一张试试")
            }
            endBusy(owner)
        }
    }

    /// 从自研文件浏览器打开图片：复制临时副本再喂 loadImageFile
    /// （它会删传入副本），应用区原文件保留。
    func openLibraryImage(url: URL) {
        guard busyMessage == nil else {
            errorMessage = "正在处理中，等它完成再打开图片"
            return
        }
        let owner = beginBusy("正在读取图片…", cancellable: false)
        Task {
            do {
                let copy = try await Task.detached(priority: .userInitiated) { () throws -> URL in
                    let dir = FileManager.default.temporaryDirectory
                        .appendingPathComponent("opened-\(UUID().uuidString)", isDirectory: true)
                    try FileManager.default.createDirectory(
                        at: dir, withIntermediateDirectories: true)
                    let copy = dir.appendingPathComponent(url.lastPathComponent)
                    let sourceSize = (try? url.resourceValues(
                        forKeys: [.fileSizeKey]))?.fileSize
                    try FileManager.default.copyItem(at: url, to: copy)
                    // 拷贝后校验大小再进解压校验：拷贝截断单独报，
                    // 不冒充存档损坏。
                    let copiedSize = (try? copy.resourceValues(
                        forKeys: [.fileSizeKey]))?.fileSize
                    if let sourceSize, copiedSize != sourceSize {
                        throw ZipArchive.ZipError(message: "图片拷贝不完整，重新选择这张图片再试")
                    }
                    return copy
                }.value
                endBusy(owner)
                loadImageFile(url: copy, archiveToLibrary: false)
            } catch {
                reportError(error, fallback: "这张图片读不出来，换一张试试")
                endBusy(owner)
            }
        }
    }

    private func applyLoadedImage(_ image: CGImage, name: String?) {
        sourceImage = image
        sourceGeneration += 1
        let displayName = name ?? "相册图片"
        imageName = displayName
        imageLabel = "\(displayName) · \(image.width)×\(image.height)"
        // 换图后旧预览作废：算好之前不显示上一张图的拼图，也不许导入。
        processedImage = nil
        processedCG = nil
        previewReady = false
        estimate = -1
        let rec = ImageProcessing.recommendedGrid(imageWidth: image.width,
                                                  imageHeight: image.height)
        gridW = rec.w
        gridH = rec.h
        refreshPreview()
    }

    /// 源图顺时针旋转 90°（图本身存反时用），墙面宽高跟着交换。
    /// 后台转（大图在主线程转会卡界面，照安卓），防连点；
    /// 旋转途中换了图就丢弃这次结果，不覆盖新图。
    func rotateImage() {
        guard let src = sourceImage, !rotating, busyMessage == nil else { return }
        rotating = true
        // 旋转完成前旧预览不算数，禁止拿未旋转的图导入。
        previewReady = false
        let generation = sourceGeneration
        Task {
            let rotated = await Task.detached(priority: .userInitiated) {
                Self.rotate90(src)
            }.value
            rotating = false
            guard generation == sourceGeneration else { return }
            guard let rotated else {
                // 旋转失败源图没变：重算预览恢复可导入状态
                // （旋转途中用户可能改过宽高，不能直接把旧预览标为有效）。
                refreshPreview()
                errorMessage = "图片太大了，旋转时内存不够，换一张小一点的试试"
                return
            }
            sourceImage = rotated
            sourceGeneration += 1
            if let imageName {
                imageLabel = "\(imageName) · \(rotated.width)×\(rotated.height)"
            }
            swap(&gridW, &gridH)
            refreshPreview()
        }
    }

    private nonisolated static func rotate90(_ src: CGImage) -> CGImage? {
        let sw = src.width, sh = src.height
        // 新图宽高互换；格式与 ImageProcessing.makeContext 一致（RGBA 预乘）
        guard let ctx = CGContext(data: nil, width: sh, height: sw,
                                  bitsPerComponent: 8, bytesPerRow: sh * 4,
                                  space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
                                      | CGBitmapInfo.byteOrder32Big.rawValue)
        else { return nil }
        ctx.interpolationQuality = .none // 90° 整转，像素一一对应不插值
        // 先翻成左上原点坐标系（与 process 同约定），再做顺时针映射
        // (x, y) -> (sh - y, x)：左上 -> 右上、右上 -> 右下
        ctx.translateBy(x: 0, y: CGFloat(sw))
        ctx.scaleBy(x: 1, y: -1)
        ctx.concatenate(CGAffineTransform(a: 0, b: 1, c: -1, d: 0,
                                          tx: CGFloat(sh), ty: 0))
        ctx.draw(src, in: CGRect(x: 0, y: 0, width: sw, height: sh))
        return ctx.makeImage()
    }

    // MARK: 预览 + 预计增量（选项变化时防抖重算）

    func refreshPreview() {
        // 代际先 +1：没有源图时也要让在途的旧预览计算作废。
        refreshGeneration += 1
        let generation = refreshGeneration
        guard let src = sourceImage else {
            previewReady = false
            return
        }
        previewReady = false
        let w = gridW, h = gridH, adapt = adapt, border = borderChoice
        let quant = quantBits, backing = backing
        let preset = inventoryPresetOptions
        // 估算用真实模板名/画名（长中文名会让模板记录变大，
        // 用占位名会低估；改名本身不触发重算，误差只剩名字长度差）。
        let tplName = normalizedTemplateName, art = effectiveArtName
        estimate = -1
        refreshTask?.cancel()
        refreshTask = Task {
            try? await Task.sleep(nanoseconds: 150_000_000)
            if Task.isCancelled { return }
            let computed = await Task.detached(priority: .userInitiated) {
                () -> (CGImage, CGImage, Int64)? in
                let borderColor: (r: UInt8, g: UInt8, b: UInt8)
                switch border {
                case 1: borderColor = (0, 0, 0)
                case 2: borderColor = (255, 255, 255)
                default: borderColor = ImageProcessing.averageEdgeColor(src: src)
                }
                guard let processed = ImageProcessing.process(
                    src: src, width: w, height: h, adapt: adapt, borderColor: borderColor)
                else { return nil }
                let tiles = ImageProcessing.tiles(of: processed, width: w, height: h)
                if tiles.count != w * h { return nil }
                let options = MapArtEngine.Options(
                    width: w, height: h, quantBits: quant,
                    templateName: tplName, artName: art, backing: backing,
                    inventoryPreset: preset)
                let delta = MapArtEngine.estimateDelta(tiles: tiles, options: options)
                // 预览显示量化后的像素（与写入存档一致，切画质预览跟着变）；
                // processedCG 仍保留未量化拼图，导入时引擎自己量化，不双重量化。
                guard let preview = ImageProcessing.previewImage(
                    tiles: tiles, width: w, height: h, quantBits: quant)
                else { return nil }
                return (processed, preview, Int64(Double(delta) * 1.15))
            }.value
            guard generation == refreshGeneration else { return }
            guard let computed else {
                // 失败就清掉旧预览/旧预计，不拿旧图冒充当前设置。
                processedImage = nil
                processedCG = nil
                estimate = -1
                previewReady = false
                errorMessage = "预览生成失败，换一张图片试试"
                return
            }
            processedCG = computed.0
            processedImage = UIImage(cgImage: computed.1)
            estimate = computed.2
            previewReady = true
        }
    }

    // MARK: 导入

    /// 输出文件名清理（照安卓 sanitizeFileBase）：显示名可能带路径分隔符
    /// 和控制字符，不能直接拼进文件路径；再截断防超文件系统上限。
    private nonisolated static func sanitizeFileBase(_ name: String) -> String {
        let raw = (name as NSString).deletingPathExtension
        var cleaned = ""
        for c in raw {
            if c.unicodeScalars.contains(where: {
                    $0.value < 0x20 || $0.value == 0x7F
                        || (0x80...0x9F).contains($0.value)
                }) || "/\\:*?\"<>|".contains(c) {
                cleaned.append("_")
            } else {
                cleaned.append(c)
            }
        }
        var base = cleaned.trimmingCharacters(in: .whitespacesAndNewlines)
        while base.hasPrefix(".") { base.removeFirst() }
        while base.hasSuffix(".") { base.removeLast() }
        base = base.trimmingCharacters(in: .whitespacesAndNewlines)
        if base.count > 60 { base = String(base.prefix(60)) }
        return base.isEmpty ? "存档" : base
    }

    func doImport() {
        guard busyMessage == nil else { return }
        guard !rotating else {
            errorMessage = "正在旋转图片，等一下再导入"
            return
        }
        guard let root = worldRoot, let processed = processedCG, previewReady else {
            errorMessage = "预览还在计算，等一下再导入"
            return
        }
        if let nameError = templateNameError ?? artNameError
            ?? presetStructureNameError {
            errorMessage = nameError
            return
        }
        // 大存档打包上限预检（选存档时算好的数据）：条目 >65535 或体积
        // ≥4GB 时 zip 写不下，导入前就报错，不写引擎、不进 pending 死循环。
        if packEntryCount > 65_535 || packTotalBytes >= 4_294_967_295 {
            errorMessage = "这个存档太大了（文件数或体积超限），暂时打包不了，换个小一点的存档试试"
            return
        }
        let normalizedTemplate = normalizedTemplateName
        // pending：上次引擎已写入、只差打包，设置没改就只重新打包，
        // 撞名检查要放行（模板本来就是这次写进去的）。
        let key = currentImportKey
        let pending = pendingMatches ? pendingResult : nil
        if templateNameTaken && pending == nil {
            errorMessage = "存档里已经有模板「\(normalizedTemplate)」了，换个模板名再导入"
            return
        }
        let owner = beginBusy(pending == nil ? "正在导入…" : "正在打包新存档…",
                              cancellable: true)
        beginBgTask(owner: owner)
        let adapter = makeProgress()
        let w = gridW, h = gridH, quant = quantBits, backing = backing
        let art = effectiveArtName
        let preset = inventoryPresetOptions
        // 打包整个解压目录（照安卓）：存档根之外的兄弟文件/文件夹也保留，
        // 不能只打存档根把 zip 里其他文件丢掉。workDir 缺失时才退回根+前缀。
        let zipRoot = workDir ?? root
        let prefix = workDir == nil ? zipPrefix : ""
        // 导出格式默认跟随导入格式：海报1-地图画-加密.zip /
        // 海报1-地图画.zip / 海报1-地图画.mcworld。
        let format = exportFormat
        let cryptoKeySnapshot = cryptoKey
        let outName = format.outputFileName(
            base: Self.sanitizeFileBase(saveName))
        // 旧导出即将被清掉，不留失效路径/旧完成页状态。
        outputURL = nil
        outputFormat = nil
        exportMessage = nil
        exportError = nil
        injected = false
        result = nil
        copied = false
        exportSaved = false
        shared = false
        Task {
            do {
                let (result, outURL) = try await Task.detached(priority: .userInitiated) {
                    // 导出网易加密版先验明文 CURRENT/MANIFEST（引擎写入前）：
                    // 验不过直接报错，不写引擎、不进 pending 死循环。
                    if format.isEncrypted {
                        try SaveCrypto.validatePlainForEncryption(
                            dbDir: root.appendingPathComponent(
                                "db", isDirectory: true),
                            worldRoot: root)
                    }
                    // 打包前再核一遍实际目录（引擎写入前）：超限抛普通错误，
                    // 不产生 pending，用户换存档即可，不会反复重试同一死路。
                    try ZipArchive.checkPackable(root: zipRoot,
                                                 prefix: prefix)
                    let result: MapArtEngine.Result
                    if let pending {
                        result = pending
                    } else {
                        let tiles = ImageProcessing.tiles(of: processed, width: w, height: h)
                        guard tiles.count == w * h else {
                            throw ImageProcessing.ImageError(
                                message: "拼图生成失败，换一张图片试试")
                        }
                        let options = MapArtEngine.Options(
                            width: w, height: h, quantBits: quant,
                            templateName: normalizedTemplate, artName: art,
                            backing: backing, inventoryPreset: preset)
                        result = try MapArtEngine.importTiles(
                            dbDir: root.appendingPathComponent("db"),
                            tiles: tiles, options: options, progress: adapter)
                    }
                    // 导出落在 Documents/导出（自研浏览器可见、文件 App 也能看）；
                    // 不再清历次导出——那是用户文件区的文件，不能替用户删。
                    // 同名原子替换（zipDirectory 内部先写临时文件成功才换名）。
                    // 网易加密版打包时 db 文件顶替成加密临时副本进包，
                    // 工作副本保持明文，完成页换格式不用反复加解密。
                    let out: URL
                    do {
                        out = try Self.packOutput(
                            zipRoot: zipRoot, prefix: prefix,
                            worldRoot: root, format: format, key: cryptoKeySnapshot,
                            outName: outName, adapter: adapter)
                    } catch {
                        // 引擎已经写入副本了：单独标记并带回结果留 pending。
                        throw ImportZipFailure(underlying: error, result: result)
                    }
                    return (result, out)
                }.value
                self.result = result
                outputURL = outURL
                outputFormat = format
                copied = false
                exportSaved = false
                shared = false
                pendingResult = nil
                pendingKey = nil
                // 完成页快照：导入这一刻的设置。
                resultArtName = art
                resultGridW = w
                resultGridH = h
                resultBacking = backing
                resultEstimate = estimate
                // 副本里已经有这个模板了：再导入一张时撞名检查要算上它。
                templateNames.insert(normalizedTemplate)
                step = 2
            } catch let failure as ImportZipFailure {
                templateNames.insert(normalizedTemplate)
                pendingResult = failure.result
                pendingKey = key
                let reason: String
                if let zipError = failure.underlying as? ZipArchive.ZipError {
                    reason = zipError.message == "已取消" ? "打包被取消了" : zipError.message
                } else if (failure.underlying as NSError).domain == NSCocoaErrorDomain
                    && (failure.underlying as NSError).code == NSFileWriteOutOfSpaceError {
                    reason = "存储空间不足"
                } else {
                    reason = "打包失败"
                }
                errorMessage = "地图画已经写入存档副本，但新存档没打包出来（\(reason)）。"
                    + "不要改设置，再点一次「导入到存档副本」只会重新打包；"
                    + "改了设置或换了图，就换个模板名再导入（这次的也会一起带上），"
                    + "或重新选择原存档再来。"
            } catch {
                // 打包上限预检失败是确定性死路：清掉 pending，
                // 不让用户反复点导入重试同一失败。
                if let zipError = error as? ZipArchive.ZipError,
                   zipError.message.contains("太大了") {
                    pendingResult = nil
                    pendingKey = nil
                }
                reportError(error, fallback: "导入失败，原存档没有被修改")
            }
            endBusy(owner)
            endBgTask(owner: owner)
        }
    }


    // MARK: 完成页导出：三格式重新打包 / 直接注入 / 恢复备份

    /// 按格式打包工作副本到 Documents/导出。网易加密版：db 明文文件
    /// 顶替成加密临时副本进包（密钥用导入时那把，自定义密钥回加密
    /// 仍是同一把；明文导入导出加密用默认密钥），工作副本保持明文。
    /// outURL 非空时打到指定位置（注入与导出同名冲突时用临时区）。
    private nonisolated static func packOutput(
        zipRoot: URL, prefix: String, worldRoot: URL,
        format: SaveFormat, key: [UInt8]?, outName: String,
        adapter: ProgressAdapter, to outURL: URL? = nil
    ) throws -> URL {
        AppFiles.ensureDirectories()
        let out = outURL ?? AppFiles.exports.appendingPathComponent(outName)
        let dbDir = worldRoot.appendingPathComponent("db", isDirectory: true)
        let fileOverride: ((String, URL) throws -> URL?)?
        if format.isEncrypted {
            try SaveCrypto.validatePlainForEncryption(
                dbDir: dbDir, worldRoot: worldRoot)
            let encryptKey = key ?? SaveCrypto.defaultKey
            let dbPath = dbDir.resolvingSymlinksInPath()
                .standardizedFileURL.path
            fileOverride = { _, fileURL in
                // 只加密世界 db 的直接子文件，兄弟文件/嵌套备份不动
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

    /// 保存/分享前确保 outputURL 是当前选的导出格式：
    /// 格式没改且文件还在就直接用；改了格式（或文件被删）先重新打包。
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
        let owner = beginBusy("正在按\(exportFormat.exportLabel)打包…",
                              cancellable: true)
        beginBgTask(owner: owner)
        let adapter = makeProgress()
        let zipRoot = workDir ?? root
        let prefix = workDir == nil ? zipPrefix : ""
        let format = exportFormat
        let key = cryptoKey
        let outName = plannedOutputName
        exportError = nil
        Task {
            do {
                let out = try await Task.detached(priority: .userInitiated) {
                    try Self.packOutput(
                        zipRoot: zipRoot, prefix: prefix, worldRoot: root,
                        format: format, key: key, outName: outName,
                        adapter: adapter)
                }.value
                outputURL = out
                outputFormat = format
                exportSaved = false
                shared = false
                endBusy(owner)
                endBgTask(owner: owner)
                completion(true)
            } catch {
                if let zip = error as? ZipArchive.ZipError,
                   zip.message == "已取消" {
                    exportError = "打包被取消了"
                } else if let crypto = error as? SaveCrypto.CryptoError {
                    exportError = crypto.message
                } else if let zip = error as? ZipArchive.ZipError {
                    exportError = zip.message
                } else {
                    exportError = "打包失败，换个导出格式再试"
                }
                endBusy(owner)
                endBgTask(owner: owner)
                completion(false)
            }
        }
    }

    /// 直接注入（UI 已二次确认）：按当前导出格式打包，备份原文件到
    /// .bak、临时校验、原子替换写回应用文件区原文件（SaveCrypto）。
    /// 外部文件 canInject 为 false，界面置灰、这里再拦一遍。
    func injectIntoSource() {
        guard busyMessage == nil else { return }
        guard let target = sourceFileURL, result != nil,
              let root = worldRoot else {
            exportError = "这个存档是从外部打开的，只能另外导出"
            return
        }
        let owner = beginBusy("正在注入到原存档…", cancellable: true)
        beginBgTask(owner: owner)
        let adapter = makeProgress()
        let zipRoot = workDir ?? root
        let prefix = workDir == nil ? zipPrefix : ""
        let format = exportFormat
        let key = cryptoKey
        let outName = plannedOutputName
        exportError = nil
        exportMessage = nil
        Task {
            do {
                let (out, backup) = try await Task.detached(
                    priority: .userInitiated
                ) { () throws -> (URL, URL) in
                    // 导出名与原文件同路径时打到临时区，避免打包先把
                    // 原文件覆盖了、备份备到的是新包
                    let exportsOut = AppFiles.exports
                        .appendingPathComponent(outName)
                    let staging: URL? = exportsOut.standardizedFileURL.path
                        == target.standardizedFileURL.path
                        ? FileManager.default.temporaryDirectory
                            .appendingPathComponent(
                                "mapart-inject-\(UUID().uuidString)-\(outName)")
                        : nil
                    let out = try Self.packOutput(
                        zipRoot: zipRoot, prefix: prefix, worldRoot: root,
                        format: format, key: key, outName: outName,
                        adapter: adapter, to: staging)
                    if adapter.isCancelled() {
                        throw ZipArchive.ZipError(message: "已取消")
                    }
                    let backup = try SaveCrypto.inject(
                        produced: out, into: target,
                        expectEncrypted: format.isEncrypted)
                    return (out, backup)
                }.value
                outputURL = out
                outputFormat = format
                injected = true
                backupAvailable = true
                exportMessage = "已直接注入「\(target.lastPathComponent)」"
                    + "（\(format.exportLabel)），原文件备份在"
                    + "「\(backup.lastPathComponent)」，注入错了可恢复备份。"
                Haptics.success()
            } catch {
                if let zip = error as? ZipArchive.ZipError,
                   zip.message == "已取消" {
                    exportError = "注入被取消了，原存档没有被修改"
                } else if let crypto = error as? SaveCrypto.CryptoError {
                    exportError = crypto.message
                } else if let zip = error as? ZipArchive.ZipError {
                    exportError = zip.message
                } else {
                    exportError = "注入失败，原存档没有被修改，可另外导出"
                }
                backupAvailable = FileManager.default.fileExists(
                    atPath: SaveCrypto.backupURL(for: target).path)
            }
            endBusy(owner)
            endBgTask(owner: owner)
        }
    }

    /// 恢复备份（UI 已确认）：.bak 校验后原子写回原文件，.bak 保留。
    func restoreBackup() {
        guard busyMessage == nil else { return }
        guard let target = sourceFileURL else {
            exportError = "这个存档是从外部打开的，没有可恢复的备份"
            return
        }
        let owner = beginBusy("正在恢复备份…", cancellable: false)
        beginBgTask(owner: owner)
        exportError = nil
        exportMessage = nil
        Task {
            do {
                try await Task.detached(priority: .userInitiated) {
                    try SaveCrypto.restoreBackup(for: target)
                }.value
                injected = false
                backupAvailable = true
                exportMessage = "已用备份恢复「\(target.lastPathComponent)」，"
                    + "备份文件还保留着。"
                Haptics.success()
            } catch {
                if let crypto = error as? SaveCrypto.CryptoError {
                    exportError = crypto.message
                } else {
                    exportError = "恢复备份失败，原文件没有被修改"
                }
            }
            endBusy(owner)
            endBgTask(owner: owner)
        }
    }

    // MARK: 专业软件风界面用的小状态/动作（清空/重置/可导入判断，逻辑与原三屏一致）

    /// 「导入生成」能不能点：与旧设置屏导入按钮的禁用条件完全一致。
    var canImport: Bool {
        busyMessage == nil && !rotating && worldRoot != nil
            && processedCG != nil && previewReady
            && templateNameError == nil && artNameError == nil
            && presetStructureNameError == nil
            && (!templateNameTaken || pendingMatches)
    }

    /// 编辑菜单「重置拼图设置」：尺寸/画质/适配/边色/背板/双命名/
    /// 背包预置回默认，已选存档和图片不动。
    func resetSettings() {
        guard busyMessage == nil else { return }
        gridW = 4
        gridH = 4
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

    /// 工具菜单「清空已选存档与图片」：设置和命名保留，导入结果一并作废
    /// （输出副本对应的是旧存档，不能再拿去保存/分享）。
    func clearSelectedFiles() {
        guard busyMessage == nil else { return }
        let oldWorkDir = workDir
        // 导出在 Documents/导出，是用户文件区的文件，清空项目不删它。
        worldRoot = nil
        workDir = nil
        zipPrefix = ""
        saveName = ""
        packEntryCount = 0
        packTotalBytes = 0
        templateNames = []
        saveLabel = nil
        importFormat = nil
        exportFormat = .decryptedZip
        writeMode = .exportCopy
        outputFormat = nil
        exportMessage = nil
        exportError = nil
        injected = false
        backupAvailable = false
        cryptoKey = nil
        sourceFileURL = nil
        sourceImage = nil
        sourceGeneration += 1
        imageName = nil
        imageLabel = nil
        processedImage = nil
        processedCG = nil
        previewReady = false
        estimate = -1
        result = nil
        outputURL = nil
        copied = false
        exportSaved = false
        shared = false
        resultArtName = ""
        resultGridW = 0
        resultGridH = 0
        resultEstimate = -1
        pendingResult = nil
        pendingKey = nil
        step = 0
        refreshPreview()
        if let oldWorkDir {
            Task.detached(priority: .background) {
                try? FileManager.default.removeItem(at: oldWorkDir)
            }
        }
    }

    /// 标题栏 ✕ / 文件菜单「清空项目」：回到初始状态（调用前界面已确认）。
    func clearProject() {
        guard busyMessage == nil else { return }
        clearSelectedFiles()
        resetSettings()
    }

    /// 工具菜单「按图片比例推荐尺寸」（照安卓）：与选图时同一公式。
    func applyRecommendedGrid() {
        guard let image = sourceImage, busyMessage == nil else { return }
        let rec = ImageProcessing.recommendedGrid(imageWidth: image.width,
                                                  imageHeight: image.height)
        gridW = rec.w
        gridH = rec.h
        refreshPreview()
    }

    func copyTemplateName() {
        // 还没导入出结果时不复制、更不冒充「已复制」；复制真正写入的
        // 模板名，不是输入框里可能改过的原文。
        guard let result else {
            copied = false
            return
        }
        UIPasteboard.general.string = result.templateName
        copied = true
        Haptics.success()
    }
}

