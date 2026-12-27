import SwiftUI
import PhotosUI
import UniformTypeIdentifiers
import UIKit
import CryptoKit

// MARK: - 工具

private func fmtBytes(_ n: Int64) -> String {
    if n < 1024 { return "\(n) B" }
    if n < 1024 * 1024 { return String(format: "%.1f KB", Double(n) / 1024) }
    return String(format: "%.1f MB", Double(n) / 1024 / 1024)
}

/// 触感反馈（iOS 原生质感的一部分）：轻点 / 成功 / 出错三档，
/// 只在关键动作上用，不到处震。
enum Haptics {
    static func tap() {
        let generator = UIImpactFeedbackGenerator(style: .light)
        generator.prepare()
        generator.impactOccurred()
    }
    static func selection() {
        UISelectionFeedbackGenerator().selectionChanged()
    }
    static func success() {
        UINotificationFeedbackGenerator().notificationOccurred(.success)
    }
    static func error() {
        UINotificationFeedbackGenerator().notificationOccurred(.error)
    }
}

// MARK: - 应用文件区（自研文件浏览器浏览范围，沙盒内）
//
// iOS 沙盒不许像安卓那样浏览整个内部存储：自研浏览器只看应用自己的
// Documents（文件 App 里也能看到，UIFileSharingEnabled 已开）+ 临时区。
// 外部存档/图片仍走系统选择器一次导入，导入后副本存进 Documents 的
// 「导入的存档 / 导入的图片」，之后就能在自研浏览器里再次打开；
// 导出从 temporaryDirectory 迁到 Documents/导出，浏览器里可见、可再保存。

enum AppFiles {
    static var documents: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
    }
    static var importedSaves: URL { documents.appendingPathComponent("导入的存档", isDirectory: true) }
    static var importedImages: URL { documents.appendingPathComponent("导入的图片", isDirectory: true) }
    static var exports: URL { documents.appendingPathComponent("导出", isDirectory: true) }
    static var temporary: URL { FileManager.default.temporaryDirectory }

    /// 浏览器左侧导航的根目录（名称 + 路径），顺序照预览的快速访问。
    static var roots: [(name: String, url: URL)] {
        [("应用文件区", documents),
         ("导入的存档", importedSaves),
         ("导入的图片", importedImages),
         ("导出", exports),
         ("临时区", temporary)]
    }

    static func ensureDirectories() {
        for dir in [importedSaves, importedImages, exports] {
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }
    }

    /// 文件内容哈希（流式 SHA-256，不整文件进内存）；读不出返回 nil。
    private static func fileHash(_ url: URL) -> String? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        var hasher = SHA256()
        // 读出错返回 nil，不能拿半截内容的哈希去比对误判同一文件。
        while true {
            let chunk: Data?
            do { chunk = try handle.read(upToCount: 256 * 1024) }
            catch { return nil }
            guard let chunk, !chunk.isEmpty else { break }
            hasher.update(data: chunk)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    /// 把外部导入的副本存进应用文件区：同名同大小且内容哈希相同才视为
    /// 同一文件不重复存（只比大小会把同名同大小的不同存档误判成已存）；
    /// 不同内容加「 (2)」后缀，绝不覆盖已有文件。失败不阻断导入本身。
    static func archiveCopy(of source: URL, into directory: URL) {
        ensureDirectories()
        let fm = FileManager.default
        let name = source.lastPathComponent
        let sourceSize = (try? source.resourceValues(forKeys: [.fileSizeKey]))?.fileSize
        var sourceHash: String?
        var dest = directory.appendingPathComponent(name)
        var suffix = 2
        while fm.fileExists(atPath: dest.path) {
            let existingSize = (try? dest.resourceValues(forKeys: [.fileSizeKey]))?.fileSize
            if let sourceSize, sourceSize == existingSize {
                if sourceHash == nil { sourceHash = fileHash(source) }
                if let sourceHash, sourceHash == fileHash(dest) { return }
            }
            let base = (name as NSString).deletingPathExtension
            let ext = (name as NSString).pathExtension
            dest = directory.appendingPathComponent(
                ext.isEmpty ? "\(base) (\(suffix))" : "\(base) (\(suffix)).\(ext)")
            suffix += 1
        }
        // 先拷临时名、校验大小一致才落正式名：拷贝中断不留截断副本
        // 在文件区里，下次从文件区打开又报损坏。
        let tmp = directory.appendingPathComponent(
            ".拷贝中-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: tmp) }
        guard (try? fm.copyItem(at: source, to: tmp)) != nil else { return }
        let copiedSize = (try? tmp.resourceValues(
            forKeys: [.fileSizeKey]))?.fileSize
        if let sourceSize, copiedSize != sourceSize { return }
        try? fm.moveItem(at: tmp, to: dest)
    }

    /// 相册图片没有文件名：按数据头判格式存进「导入的图片」。
    static func archiveImageData(_ data: Data) {
        ensureDirectories()
        let ext: String
        if data.starts(with: [0x89, 0x50, 0x4E, 0x47]) { ext = "png" }
        else if data.starts(with: [0xFF, 0xD8]) { ext = "jpg" }
        else if data.starts(with: [0x47, 0x49, 0x46]) { ext = "gif" }
        else if data.count > 12,
                String(bytes: data[4..<8], encoding: .ascii) == "ftyp" { ext = "heic" }
        else { ext = "img" }
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        let unique = String(UUID().uuidString.prefix(8))
        let name = "相册图片-\(formatter.string(from: Date()))-\(unique).\(ext)"
        let dest = importedImages.appendingPathComponent(name)
        if !FileManager.default.fileExists(atPath: dest.path) {
            try? data.write(to: dest)
        }
    }

    /// 旧版导出在 temporaryDirectory/exports：搬到 Documents/导出，
    /// 同名已存在就不覆盖（新导出为准），搬完清掉旧目录里的已搬文件。
    static func migrateLegacyExports() {
        ensureDirectories()
        let legacy = temporary.appendingPathComponent("exports", isDirectory: true)
        guard let items = try? FileManager.default.contentsOfDirectory(
            at: legacy, includingPropertiesForKeys: nil) else { return }
        for item in items {
            let dest = exports.appendingPathComponent(item.lastPathComponent)
            if !FileManager.default.fileExists(atPath: dest.path) {
                try? FileManager.default.moveItem(at: item, to: dest)
            }
        }
    }
}

// MARK: - UIKit 选择器（不用 SwiftUI presentation 修饰符）
//
// v0.1.0 真机反馈「选择不了东西」：同一 View 叠 .alert + .fileImporter +
// .photosPicker + .fileExporter 四个 presentation 修饰符会互相冲突，选择器
// 弹不出/点了没反应。全部改走 UIKit 官方选择器，从 key window 顶层 VC present，
// SwiftUI 侧只留 .alert。存档类型放宽到 .data 兜底，保证 zip/.mcworld 不灰。

private final class DocumentPickerDelegate: NSObject, UIDocumentPickerDelegate {
    var onPick: ((URL) -> Void)?
    func documentPicker(_ controller: UIDocumentPickerViewController,
                        didPickDocumentsAt urls: [URL]) {
        if let url = urls.first { onPick?(url) }
        PickerPresenter.release(self)
    }
    func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
        PickerPresenter.release(self)
    }
}

private final class PhotoPickerDelegate: NSObject, PHPickerViewControllerDelegate {
    var onData: ((Data) -> Void)?
    var onError: (() -> Void)?
    var onStarted: (() -> Void)?
    func picker(_ picker: PHPickerViewController,
                didFinishPicking results: [PHPickerResult]) {
        guard let provider = results.first?.itemProvider else {
            picker.dismiss(animated: true)
            PickerPresenter.release(self) // 用户取消
            return
        }
        // 读图是异步的：先通知 UI 进入忙碌状态，免得这段时间里
        // 用户又点一次选择、两张图竞态互相覆盖。
        onStarted?()
        picker.dismiss(animated: true)
        // 读图是异步的：先把回调取出来捕获，读完再释放 delegate，
        // 不能提前 release，否则回调跟着 delegate 一起没了。
        let onData = self.onData
        let onError = self.onError
        provider.loadDataRepresentation(forTypeIdentifier: UTType.image.identifier) { data, _ in
            DispatchQueue.main.async {
                PickerPresenter.release(self)
                if let data {
                    onData?(data)
                } else {
                    onError?()
                }
            }
        }
    }
}

enum PickerPresenter {
    /// delegate 是弱引用，present 期间靠这里强持有，回调/取消后释放。
    private static var retained: [AnyObject] = []

    fileprivate static func release(_ object: AnyObject) {
        retained.removeAll { $0 === object }
    }

    private static func rootViewController() -> UIViewController? {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let scene = scenes.first { $0.activationState == .foregroundActive } ?? scenes.first
        let window = scene?.keyWindow ?? scene?.windows.first
        return window?.rootViewController
    }

    /// 已有选择器/弹窗在场时不再叠第二个（连点按钮会叠出两个选择器，
    /// 关掉一个底下还有一个）。所有选择器都从根界面弹出。
    /// 弹窗正在消失动画中时允许排队：刚关掉报错弹窗就点选择，
    /// 不能因为动画没结束就点了没反应。
    private static func canPresent() -> Bool {
        guard let root = rootViewController() else { return false }
        guard let presented = root.presentedViewController else { return true }
        return presented.isBeingDismissed
    }

    private static func present(_ viewController: UIViewController, attempt: Int = 0) {
        guard let root = rootViewController() else { return }
        if let presented = root.presentedViewController {
            if presented.isBeingDismissed && attempt < 3 {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
                    present(viewController, attempt: attempt + 1)
                }
            }
            return
        }
        // iPad 上 popover 必须有锚点，否则崩溃。
        if let popover = viewController.popoverPresentationController {
            popover.sourceView = root.view
            popover.sourceRect = CGRect(x: root.view.bounds.midX,
                                        y: root.view.bounds.midY,
                                        width: 0, height: 0)
            popover.permittedArrowDirections = []
        }
        root.present(viewController, animated: true)
    }

    /// 选存档：类型放宽（zip + mcworld 动态类型 + .data 兜底），asCopy 拿到副本，
    /// 原存档不被修改，也无需 security scope。返回 false 表示没弹出来，
    /// 调用方要给用户反馈，不能点了没反应。
    @discardableResult
    static func presentSavePicker(onPick: @escaping (URL) -> Void) -> Bool {
        guard canPresent() else { return false }
        var types: [UTType] = [.zip, .data]
        if let mcworld = UTType(filenameExtension: "mcworld") {
            types.append(mcworld)
        }
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: types,
                                                    asCopy: true)
        let delegate = DocumentPickerDelegate()
        delegate.onPick = onPick
        picker.delegate = delegate
        picker.allowsMultipleSelection = false
        retained.append(delegate)
        present(picker)
        return true
    }

    /// 从文件选图片。
    @discardableResult
    static func presentImageFilePicker(onPick: @escaping (URL) -> Void) -> Bool {
        guard canPresent() else { return false }
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: [.image],
                                                    asCopy: true)
        let delegate = DocumentPickerDelegate()
        delegate.onPick = onPick
        picker.delegate = delegate
        picker.allowsMultipleSelection = false
        retained.append(delegate)
        present(picker)
        return true
    }

    /// 从相册选图片（PHPicker，进程外选择，不需要相册权限弹窗）。
    @discardableResult
    static func presentPhotoPicker(onData: @escaping (Data) -> Void,
                                   onError: @escaping () -> Void,
                                   onStarted: @escaping () -> Void) -> Bool {
        guard canPresent() else { return false }
        var configuration = PHPickerConfiguration(photoLibrary: .shared())
        configuration.filter = .images
        configuration.selectionLimit = 1
        let picker = PHPickerViewController(configuration: configuration)
        let delegate = PhotoPickerDelegate()
        delegate.onData = onData
        delegate.onError = onError
        delegate.onStarted = onStarted
        picker.delegate = delegate
        retained.append(delegate)
        present(picker)
        return true
    }

    /// 保存新存档：导出到用户选的位置（asCopy，导出文件保留供分享）。
    /// 保存成功回调 onSaved 给用户反馈（照安卓「新存档已保存」）。
    /// 输出名带「-地图画」后缀，与原存档同目录也不会同名覆盖。
    @discardableResult
    static func presentExport(url: URL, onSaved: @escaping () -> Void) -> Bool {
        guard canPresent() else { return false }
        let picker = UIDocumentPickerViewController(forExporting: [url], asCopy: true)
        let delegate = DocumentPickerDelegate()
        delegate.onPick = { _ in onSaved() }
        picker.delegate = delegate
        retained.append(delegate)
        present(picker)
        return true
    }

    /// 分享新存档。真分享出去才回调 onShared，用户取消不算。
    @discardableResult
    static func presentShare(url: URL, onShared: @escaping () -> Void) -> Bool {
        guard canPresent() else { return false }
        let activity = UIActivityViewController(activityItems: [url],
                                                applicationActivities: nil)
        activity.completionWithItemsHandler = { _, completed, _, _ in
            if completed { onShared() }
        }
        present(activity)
        return true
    }
}

/// 引擎进度适配器：后台线程回调，取消标志线程安全，UI 更新由 Model 切回主线程。
final class ProgressAdapter: MapArtEngine.Progress {
    private let lock = NSLock()
    private var cancelledFlag = false
    private var lastStage = ""
    private var lastSent = Date.distantPast
    var onUpdate: ((String) -> Void)?

    func onProgress(stage: String, done: Int64, total: Int64) {
        // 解压逐文件回调，文件多时别把主线程刷爆：同阶段 0.1 秒内只发一次。
        lock.lock()
        let now = Date()
        if stage == lastStage && now.timeIntervalSince(lastSent) < 0.1 {
            lock.unlock()
            return
        }
        lastStage = stage
        lastSent = now
        lock.unlock()
        onUpdate?(total > 0 ? "\(stage)（\(done)/\(total)）" : stage)
    }
    func isCancelled() -> Bool {
        lock.lock(); defer { lock.unlock() }
        return cancelledFlag
    }
    func cancel() {
        lock.lock(); cancelledFlag = true; lock.unlock()
    }
}

/// 引擎已写入副本、但打包 zip 失败/被取消：与引擎阶段失败分开处理，
/// 否则用户重试只会撞上「模板名已存在」还不知道为什么。
/// 带回引擎结果留作 pending：不改设置再点导入只重新打包（照安卓）。
private struct ImportZipFailure: Error {
    let underlying: Error
    let result: MapArtEngine.Result
}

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

// MARK: - 橙线界面（双线游荡 + 原生 Liquid Glass + iPad 自适应三栏，逻辑不动）
//
// 质感：陶土橙双线全屏不规律游荡（装饰层不吞触摸），正文卡实色，
// 玻璃只给承载层（底栏/分段/主按钮/开关滑杆），iPhone 悬浮玻璃底栏、
// iPad 三栏无底栏；衬线大标题、简约短名、深浅适配。
// 布局按宽度三档：≥1024pt 双面板内嵌三栏；700–1023pt 右面板内嵌、
// 左面板抽屉；iPhone / Split View 窄宽双抽屉，画布永远优先不被挤没。
// 标题栏三键是真功能（iOS 不能真最小化/退出，不假装）：
// — 收起左右面板只留画布；▢ 专注画布开关（连菜单/工具栏一起收）；
// ✕ 清空当前项目回到初始状态（先确认）。
// 选择器仍全部走 UIKit 官方选择器（PickerPresenter），SwiftUI 侧只有一个 alert
// 和一个 sheet，避免 presentation 修饰符互相冲突（v0.1.0 真机教训）。

private extension Color {
    init(rgb: UInt32) {
        self.init(red: Double((rgb >> 16) & 0xFF) / 255,
                  green: Double((rgb >> 8) & 0xFF) / 255,
                  blue: Double(rgb & 0xFF) / 255)
    }
}

/// 胶囊按钮：高度 ≥44pt。白字主操作走原生 Liquid Glass（橙色 tint），
/// 正文按钮实色——玻璃只给承载层，不糊满一屏。
/// 主按钮玻璃面 / 正文按钮实色面，二选一不叠层。
private struct OrangeButtonSurface: ViewModifier {
    let background: Color
    let border: Color
    let glass: Bool
    let pressed: Bool
    func body(content: Content) -> some View {
        if glass {
            content.glassEffect(.regular.tint(background).interactive(),
                                in: Capsule())
        } else {
            content
                .background(background.opacity(pressed ? 0.72 : 1),
                            in: Capsule())
                .overlay(Capsule().stroke(border, lineWidth: 1))
        }
    }
}

/// 双根橙线完全动态游荡：控制点以不同频率/相位正弦叠加持续漂移，
/// 一会儿左一会儿右、甩动打圈横穿，永不静止（减少动态时除外）。
/// 地图画自己的语言：线穿过中段的地图块拼图格（带 1-1 编号的展示框墙
/// 暗示），不抄网站/工坊构图。纯装饰，绝不吞触摸。
private struct OrangeLinesView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme

    /// 锚点（归一化坐标）：横穿全屏、在拼图格区打圈、再甩向对侧。
    /// 每点漂移幅度/频率/相位各不相同，轨迹永不重复成固定线。
    private static let anchors: [(x: Double, y: Double, ax: Double, ay: Double,
                                  fx: Double, fy: Double, phase: Double)] = [
        (-0.06, 0.14, 0.10, 0.09, 0.31, 0.47, 0.0),
        (0.34, 0.08, 0.22, 0.10, 0.23, 0.41, 1.7),
        (0.82, 0.20, 0.18, 0.13, 0.37, 0.29, 3.1),
        (0.58, 0.38, 0.26, 0.11, 0.27, 0.53, 0.6),
        (0.30, 0.50, 0.20, 0.14, 0.43, 0.31, 2.4),
        (0.62, 0.58, 0.24, 0.12, 0.29, 0.49, 4.2),
        (0.88, 0.74, 0.16, 0.13, 0.39, 0.27, 1.1),
        (0.42, 0.86, 0.25, 0.10, 0.25, 0.45, 5.0),
        (1.06, 0.94, 0.10, 0.08, 0.33, 0.39, 2.9),
    ]

    private func points(in size: CGSize, time: Double,
                        mirror: Bool) -> [CGPoint] {
        Self.anchors.map { a in
            let dx = a.ax * sin(time * a.fx * 2 * .pi + a.phase)
                + a.ax * 0.45 * sin(time * a.fy * 3.7 + a.phase * 2.3)
            let dy = a.ay * cos(time * a.fy * 2 * .pi + a.phase * 1.3)
                + a.ay * 0.45 * sin(time * a.fx * 4.3 + a.phase)
            let x = mirror ? 1 - (a.x + dx) : a.x + dx
            return CGPoint(x: x * size.width, y: (a.y + dy) * size.height)
        }
    }

    /// Catmull-Rom 平滑成贝塞尔，点数克制（9 点）保帧率。
    private func smoothPath(_ pts: [CGPoint]) -> Path {
        var path = Path()
        guard pts.count > 2 else { return path }
        path.move(to: pts[0])
        for i in 0..<(pts.count - 1) {
            let p0 = pts[max(0, i - 1)], p1 = pts[i]
            let p2 = pts[i + 1], p3 = pts[min(pts.count - 1, i + 2)]
            let c1 = CGPoint(x: p1.x + (p2.x - p0.x) / 6,
                             y: p1.y + (p2.y - p0.y) / 6)
            let c2 = CGPoint(x: p2.x - (p3.x - p1.x) / 6,
                             y: p2.y - (p3.y - p1.y) / 6)
            path.addCurve(to: p2, control1: c1, control2: c2)
        }
        return path
    }

    /// 地图块拼图格：4×3 展示框墙暗示 + 行-列编号，线从格间穿过。
    private func drawTileGrid(_ context: inout GraphicsContext,
                              size: CGSize) {
        let cols = 4, rows = 3
        let cell = max(12, min(size.width, size.height) * 0.16)
        let originX = (size.width - cell * CGFloat(cols)) / 2
        let originY = size.height * 0.40
        let stroke = Color(rgb: 0xD97757)
            .opacity(colorScheme == .dark ? 0.13 : 0.16)
        for r in 0..<rows {
            for c in 0..<cols {
                let rect = CGRect(x: originX + CGFloat(c) * cell + 2,
                                  y: originY + CGFloat(r) * cell + 2,
                                  width: cell - 4, height: cell - 4)
                context.stroke(Path(roundedRect: rect, cornerRadius: 6),
                               with: .color(stroke), lineWidth: 1)
                let label = Text("\(r + 1)-\(c + 1)")
                    .font(.system(size: 8))
                    .foregroundColor(stroke)
                context.draw(label,
                             at: CGPoint(x: rect.minX + 11, y: rect.maxY - 8))
            }
        }
    }

    private func draw(_ context: inout GraphicsContext, size: CGSize,
                      time: Double) {
        // 首帧布局尺寸可能为 0：负宽高矩形会让 CoreGraphics 断言闪退，先守卫
        guard size.width > 8, size.height > 8 else { return }
        let t = time.truncatingRemainder(dividingBy: 3600)
        drawTileGrid(&context, size: size)
        let thick = smoothPath(points(in: size, time: t, mirror: false))
        let thin = smoothPath(points(in: size, time: t * 0.82 + 40,
                                     mirror: true))
        context.stroke(thin,
                       with: .color(Color(rgb: colorScheme == .dark
                                          ? 0xC97B54 : 0xE8A87C)
                           .opacity(0.75)),
                       style: StrokeStyle(lineWidth: 1.4, lineCap: .round))
        context.stroke(thick,
                       with: .color(Color(rgb: 0xD97757)
                           .opacity(colorScheme == .dark ? 0.85 : 0.9)),
                       style: StrokeStyle(lineWidth: 2.6, lineCap: .round))
    }

    var body: some View {
        Group {
            if reduceMotion {
                Canvas { context, size in draw(&context, size: size, time: 0) }
            } else {
                TimelineView(.animation(minimumInterval: 1.0 / 30.0)) {
                    timeline in
                    Canvas { context, size in
                        draw(&context, size: size,
                             time: timeline.date
                                 .timeIntervalSinceReferenceDate)
                    }
                }
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

private struct ProButtonStyle: ButtonStyle {
    let background: Color
    let foreground: Color
    let border: Color
    var fillWidth = false
    var horizontalPadding: CGFloat = 16
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.subheadline.weight(.semibold))
            .lineLimit(1)
            .minimumScaleFactor(0.8)
            .foregroundStyle(foreground)
            .padding(.horizontal, horizontalPadding)
            .frame(maxWidth: fillWidth ? .infinity : nil, minHeight: 44)
            .modifier(OrangeButtonSurface(background: background,
                                          border: border,
                                          glass: foreground == .white,
                                          pressed: configuration.isPressed))
            .scaleEffect(configuration.isPressed ? 0.97 : 1)
            .animation(.spring(response: 0.28, dampingFraction: 0.8),
                       value: configuration.isPressed)
            .opacity(isEnabled ? 1 : 0.4)
    }
}

private enum InfoSheet: String, Identifiable {
    case done, help, about, estimate, dedup, browserOpenSave, browserOpenImage, browserSave, onboarding, settings
    var id: String { rawValue }
}

private extension View {
    /// 正文实色卡：大圆角连续曲线裁切 + 橙调描边（面板/画布共用）。
    func cardStyle(border: Color) -> some View {
        self.clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous)
                .stroke(border, lineWidth: 1))
    }

    /// 栏面透明，让橙线从栏后游过；只留指定边发丝线分层。
    func barSurface(border: Color, edge: Alignment) -> some View {
        self.overlay(alignment: edge) {
            Rectangle().fill(border).frame(height: 1)
        }
    }
}

/// 面板布局三档（按可用宽度，不按设备型号——Split View / Stage Manager
/// 窗口宽度才是真的）：regular 双面板内嵌，medium 右内嵌左抽屉，
/// compact 双抽屉。旧版 ≥700pt 就三栏，700pt 时画布只剩约 150pt，是真 bug。
private enum PanelLayout {
    case compact, medium, regular
    var leftInline: Bool { self == .regular }
    var rightInline: Bool { self != .compact }
    static func forWidth(_ width: CGFloat) -> PanelLayout {
        if width >= 1024 { return .regular }
        if width >= 700 { return .medium }
        return .compact
    }
}

struct ContentView: View {
    @StateObject private var model = MapArtModel()
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    // 面板/布局状态
    @State private var showLeft = true
    @State private var showRight = true
    @State private var focusCanvas = false
    @State private var overlayLeft = false
    @State private var overlayRight = false
    // 选中地图块（1 起，列/行）
    @State private var selectedCol = 1
    @State private var selectedRow = 1
    // 画布缩放（捏合真缩放，状态栏显示百分比）
    @State private var zoom: CGFloat = 1
    @State private var baseZoom: CGFloat = 1
    // 深浅色：0 跟随系统 1 浅色 2 深色，持久化冷启动保留
    @AppStorage("schemeChoice") private var schemeChoice = 0
    // 开屏引导首次只自动看一遍，之后只能从设置重看
    @AppStorage("orangeOnboardingSeen") private var onboardingSeen = false
    // 文件浏览器「— 收起」保留位置：记住上次目录，重开回到原处；
    // 持久化，进程被杀重开也还在（失效路径浏览器自己会回默认目录）
    @AppStorage("browserLastDir") private var browserLastDirStorage = ""
    private var browserLastDir: Binding<String?> {
        Binding(get: { browserLastDirStorage.isEmpty ? nil : browserLastDirStorage },
                set: { browserLastDirStorage = $0 ?? "" })
    }
    // 右面板命名输入框焦点（聚焦时描边变主题色）
    // 弹窗：单一 sheet + 单一 alert
    @State private var sheet: InfoSheet?
    @State private var confirmingClear = false
    /// 完成页二次确认：1 直接注入 2 恢复备份（sheet 内单个 alert）。
    @State private var confirmExportAction: Int?

    // MARK: 配色（橙线：奶油纸/暖黑底，陶土橙线，深橙主钮白字）

    private var isDark: Bool { colorScheme == .dark }
    private var windowBg: Color {
        isDark ? Color(rgb: 0x1C1917) : Color(rgb: 0xFAF9F5)
    }
    private var panelBg: Color {
        isDark ? Color(rgb: 0x292524) : Color.white
    }
    private var canvasBg: Color {
        isDark ? Color(rgb: 0x211D1A) : Color(rgb: 0xF3EDE3)
    }
    private var fieldBg: Color {
        isDark ? Color(rgb: 0x332E2A) : Color(rgb: 0xF6F1E8)
    }
    private var borderColor: Color {
        Color(rgb: 0xD97757).opacity(isDark ? 0.28 : 0.22)
    }
    private var secondaryText: Color {
        isDark ? Color(rgb: 0xB8ADA2) : Color(rgb: 0x6B5D52)
    }
    // accent 小字压浅底用深一档橙，对比度才够
    private var accent: Color {
        isDark ? Color(rgb: 0xE8A87C) : Color(rgb: 0xB9552F)
    }
    private var primaryBg: Color { Color(rgb: 0xB9552F) }
    private var accentBg: Color { accent.opacity(isDark ? 0.20 : 0.12) }
    private var amberBg: Color { isDark ? Color(rgb: 0x3D3010) : Color(rgb: 0xFDF3D6) }
    private var amberText: Color { isDark ? Color(rgb: 0xF5C860) : Color(rgb: 0x7A5206) }
    private var dangerText: Color { isDark ? Color(rgb: 0xFF6961) : Color(rgb: 0xC81E1E) }
    private var toolbarButtonBg: Color {
        isDark ? Color(rgb: 0x332E2A) : Color.white
    }

    private var preferredScheme: ColorScheme? {
        switch schemeChoice {
        case 1: return .light
        case 2: return .dark
        default: return nil
        }
    }

    // MARK: 主体

    var body: some View {
        GeometryReader { geo in
            let layout = PanelLayout.forWidth(geo.size.width)
            // 矮窗口（Stage Manager / 分屏横置）：状态栏先让位给画布，
            // 信息在工具栏预计增量和右面板里都有，不丢功能
            let compactHeight = geo.size.height < 560
            ZStack {
                windowBg.ignoresSafeArea()
                OrangeLinesView().ignoresSafeArea()
                VStack(spacing: 0) {
                    titleBar(layout: layout)
                    if !focusCanvas {
                        menuBar(layout: layout)
                        toolBar(layout: layout)
                    }
                    mainArea(layout: layout, size: geo.size)
                    if !compactHeight {
                        statusBar(layout: layout)
                    }
                }
            }
            .animation(.spring(response: 0.38, dampingFraction: 0.88),
                       value: overlayLeft)
            .animation(.spring(response: 0.38, dampingFraction: 0.88),
                       value: overlayRight)
            .animation(.spring(response: 0.38, dampingFraction: 0.88),
                       value: focusCanvas)
            .safeAreaInset(edge: .bottom, spacing: 0) {
                if layout == .compact && !focusCanvas {
                    bottomNav(layout: layout)
                }
            }
        }
        .tint(accent)
        .preferredColorScheme(preferredScheme)
        // 状态栏永远显示，不隐藏。
        .statusBarHidden(false)
        .onOpenURL { url in
            sheet = nil
            model.openExternalSave(url: url)
        }
        .overlay { busyOverlay }
        .alert(alertTitle, isPresented: alertBinding) {
            if confirmingClear {
                Button("清空项目", role: .destructive) {
                    confirmingClear = false
                    model.clearProject()
                    selectedCol = 1
                    selectedRow = 1
                    zoom = 1
                    baseZoom = 1
                }
                Button("取消", role: .cancel) { confirmingClear = false }
            } else {
                Button("知道了", role: .cancel) { model.errorMessage = nil }
            }
        } message: {
            Text(alertMessage)
        }
        .sheet(item: $sheet) { item in
            sheetContent(item)
        }
        .task {
            // 首帧未入窗口层级就呈现 sheet 会触发呈现竞态闪退，等界面站稳再弹
            if !onboardingSeen && sheet == nil {
                try? await Task.sleep(nanoseconds: 600_000_000)
                if !onboardingSeen && sheet == nil {
                    sheet = .onboarding
                }
            }
        }
        .onChange(of: model.step) { _, newStep in
            // 导入成功（模型把 step 置 2）就弹完成信息，内容与旧完成页一致。
            if newStep == 2 {
                Haptics.success()
                sheet = .done
            }
        }
        .onChange(of: model.errorMessage) { _, newValue in
            if newValue != nil { Haptics.error() }
        }
        .onChange(of: model.imageLabel) { _, _ in
            zoom = 1
            baseZoom = 1
        }
        .onChange(of: model.gridW) { _, newValue in
            selectedCol = min(selectedCol, max(1, newValue))
            model.refreshPreview()
        }
        .onChange(of: model.gridH) { _, newValue in
            selectedRow = min(selectedRow, max(1, newValue))
            model.refreshPreview()
        }
        .onChange(of: model.quantBits) { _, _ in model.refreshPreview() }
        .onChange(of: model.adapt) { _, _ in model.refreshPreview() }
        .onChange(of: model.borderChoice) { _, _ in model.refreshPreview() }
        .onChange(of: model.backing) { _, _ in model.refreshPreview() }
        // 预置开关影响预计增量（多一条玩家记录），重算估算
        .onChange(of: model.presetEnabled) { _, _ in model.refreshPreview() }
    }

    private var alertTitle: String { confirmingClear ? "清空当前项目？" : "出问题了" }
    private var alertMessage: String {
        confirmingClear
            ? "已选的存档、图片、导入结果和拼图设置都会清掉，回到初始状态。原存档文件不会被动。"
            : (model.errorMessage ?? "")
    }
    private var alertBinding: Binding<Bool> {
        Binding(get: { confirmingClear || model.errorMessage != nil },
                set: { if !$0 { confirmingClear = false; model.errorMessage = nil } })
    }

    @ViewBuilder
    private var busyOverlay: some View {
        if let message = model.busyMessage {
            ZStack {
                Color.black.opacity(0.35).ignoresSafeArea()
                // 大字号/矮窗口时卡片可滚动，不溢出屏幕
                ScrollView { busyCard(message: message) }
                .padding(32)
            }
        }
    }

    private func busyCard(message: String) -> some View {
        VStack(spacing: 16) {
            Text("处理中").font(.headline)
            HStack(spacing: 14) {
                ProgressView()
                Text(message)
                    .font(.subheadline)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
            }
            if model.busyCancellable {
                Button("取消", role: .cancel) { model.cancelBusy() }
                    .buttonStyle(ProButtonStyle(background: toolbarButtonBg,
                                                foreground: .primary,
                                                border: borderColor))
            }
        }
        .padding(24)
        .frame(maxWidth: 420)
        .background(panelBg,
                    in: RoundedRectangle(cornerRadius: 24, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 24, style: .continuous)
            .stroke(borderColor, lineWidth: 1))
        .shadow(color: .black.opacity(0.22), radius: 24, y: 8)
    }

    // MARK: 标题栏

    private var displayTitle: String {
        if model.sourceImage != nil || model.saveLabel != nil {
            return "地图画导入 · \(model.effectiveArtName)"
        }
        return "地图画导入"
    }

    private func titleBar(layout: PanelLayout) -> some View {
        let canCollapse = layout.leftInline || layout.rightInline
            || overlayLeft || overlayRight
        return HStack(spacing: 10) {
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(LinearGradient(colors: [accent, primaryBg],
                                     startPoint: .topLeading,
                                     endPoint: .bottomTrailing))
                .frame(width: 28, height: 28)
                .overlay(Image(systemName: "map.fill")
                    .font(.subheadline.weight(.bold))
                    .foregroundStyle(.white))
                .shadow(color: accent.opacity(0.35), radius: 5, y: 2)
                .accessibilityHidden(true)
            Text(displayTitle)
                .font(.system(.title3, design: .serif).weight(.semibold))
                .lineLimit(1)
                .minimumScaleFactor(0.75)
                .truncationMode(.middle)
            Spacer(minLength: 4)
            if canCollapse {
                windowButton(symbol: "minus", label: "收起左右面板，只留画布") {
                    focusCanvas = false
                    if layout.leftInline { showLeft = false }
                    if layout.rightInline { showRight = false }
                    overlayLeft = false
                    overlayRight = false
                }
            }
            windowButton(symbol: focusCanvas ? "arrow.down.right.and.arrow.up.left"
                                             : "square",
                         label: focusCanvas ? "退出专注画布，恢复面板" : "专注画布") {
                focusCanvas.toggle()
                overlayLeft = false
                overlayRight = false
                if !focusCanvas {
                    showLeft = true
                    showRight = true
                }
            }
            windowButton(symbol: "xmark", label: "清空当前项目", danger: true) {
                if model.busyMessage == nil {
                    confirmingClear = true
                } else {
                    model.errorMessage = "正在处理中，等它完成再清空项目"
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 6)
        .frame(minHeight: 50)
        .barSurface(border: borderColor, edge: .bottom)
    }

    /// 圆形实色小按钮（视觉 36pt、命中 44pt）。
    private func windowButton(symbol: String, label: String,
                              danger: Bool = false,
                              action: @escaping () -> Void) -> some View {
        Button {
            Haptics.tap()
            action()
        } label: {
            Image(systemName: symbol)
                .font(.footnote.weight(.semibold))
                .foregroundStyle(danger ? dangerText : Color.primary)
                .frame(width: 36, height: 36)
                .background(fieldBg, in: Circle())
                .overlay(Circle().stroke(borderColor, lineWidth: 1))
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }

    // MARK: 悬浮玻璃底栏（iPhone 单栏；iPad 三栏无底栏）

    private func bottomNav(layout: PanelLayout) -> some View {
        GlassEffectContainer(spacing: 8) {
            HStack(spacing: 4) {
                navItem("项目", symbol: "folder",
                        selected: overlayLeft) {
                    toggleLeftPanel(layout: layout)
                }
                navItem("画布", symbol: "map",
                        selected: !overlayLeft && !overlayRight) {
                    Haptics.tap()
                    overlayLeft = false
                    overlayRight = false
                }
                navItem("属性", symbol: "slider.horizontal.3",
                        selected: overlayRight) {
                    toggleRightPanel(layout: layout)
                }
                navItem("设置", symbol: "gearshape", selected: false) {
                    Haptics.tap()
                    sheet = .settings
                }
            }
            .padding(6)
            .glassEffect(.regular.interactive(), in: Capsule())
        }
        .padding(.horizontal, 24)
        .padding(.top, 8)
        .padding(.bottom, 8)
    }

    private func navItem(_ title: String, symbol: String, selected: Bool,
                         action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 2) {
                Image(systemName: symbol)
                    .font(.body.weight(.medium))
                Text(title).font(.caption2.weight(selected ? .semibold : .regular))
            }
            .foregroundStyle(selected ? accent : Color.primary.opacity(0.72))
            .frame(maxWidth: .infinity, minHeight: 48)
            .background(selected ? accentBg : Color.clear, in: Capsule())
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    // MARK: 菜单栏（每项都是真功能）

    private func menuBar(layout: PanelLayout) -> some View {
        // 窄屏 / Split View 下 7 个菜单放不下：横向滚动，不截断不溢出
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                fileMenu
                editMenu
                importMenu
                exportMenu
                viewMenu(layout: layout)
                toolsMenu
                helpMenu
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 5)
        }
        .barSurface(border: borderColor, edge: .bottom)
    }

    private func menuLabel(_ title: String) -> some View {
        Text(title)
            .font(.subheadline.weight(.medium))
            .foregroundStyle(Color.primary)
            .lineLimit(1)
            .padding(.horizontal, 14)
            .frame(minHeight: 44)
            .background(fieldBg, in: Capsule())
            .overlay(Capsule().stroke(borderColor, lineWidth: 1))
            .contentShape(Capsule())
    }

    private var fileMenu: some View {
        Menu {
            Button { openSave() } label: { Label("打开存档…", systemImage: "archivebox") }
            Button { openSaveFromFilesApp() } label: {
                Label("从文件 App 打开存档…", systemImage: "folder")
            }
            Menu("选择图片") {
                Button { chooseImageFromLibrary() } label: {
                    Label("从应用文件区选择", systemImage: "folder")
                }
                Button { choosePhoto() } label: {
                    Label("从相册选择", systemImage: "photo.on.rectangle")
                }
                Button { chooseImageFile() } label: {
                    Label("从文件选择", systemImage: "doc")
                }
            }
            Divider()
            Button(role: .destructive) { confirmingClear = true } label: {
                Label("清空项目…", systemImage: "trash")
            }
                .disabled(model.busyMessage != nil)
        } label: { menuLabel("文件") }
    }

    private var exportMenu: some View {
        Menu {
            Button { saveCopy() } label: {
                Label("保存副本到应用文件区…", systemImage: "square.and.arrow.down")
            }
                .disabled(model.result == nil || model.busyMessage != nil)
            Button { saveCopyToFilesApp() } label: {
                Label("保存到文件 App…", systemImage: "folder")
            }
                .disabled(model.result == nil || model.busyMessage != nil)
            Button { shareOutput() } label: {
                Label("分享新存档", systemImage: "square.and.arrow.up")
            }
                .disabled(model.result == nil || model.busyMessage != nil)
            Divider()
            Button { model.copyTemplateName() } label: {
                Label("复制模板名", systemImage: "doc.on.doc")
            }
            .disabled(model.result == nil)
        } label: { menuLabel("导出") }
    }

    private var editMenu: some View {
        Menu {
            Button { model.rotateImage() } label: {
                Label("旋转 90°", systemImage: "rotate.right")
            }
                .disabled(model.sourceImage == nil || model.rotating
                          || model.busyMessage != nil)
            Button { model.copyTemplateName() } label: {
                Label("复制模板名", systemImage: "doc.on.doc")
            }
            .disabled(model.result == nil)
            Divider()
            Button { model.resetSettings() } label: {
                Label("重置拼图设置", systemImage: "arrow.counterclockwise")
            }
                .disabled(model.busyMessage != nil)
        } label: { menuLabel("编辑") }
    }

    private var importMenu: some View {
        Menu {
            Button { model.doImport() } label: {
                Label("导入生成", systemImage: "square.grid.3x3.fill")
            }
                .disabled(!model.canImport)
            Button { sheet = .done } label: {
                Label("查看导入结果", systemImage: "checkmark.circle")
            }
                .disabled(model.result == nil)
            Divider()
            Button { sheet = .estimate } label: {
                Label("预计增量说明", systemImage: "chart.bar")
            }
        } label: { menuLabel("导入") }
    }

    private func viewMenu(layout: PanelLayout) -> some View {
        Menu {
            Button(leftPanelVisible(layout: layout) ? "隐藏左面板" : "显示左面板") {
                toggleLeftPanel(layout: layout)
            }
            Button(rightPanelVisible(layout: layout) ? "隐藏右面板" : "显示右面板") {
                toggleRightPanel(layout: layout)
            }
            Button(focusCanvas ? "退出专注画布" : "专注画布") {
                focusCanvas.toggle()
                overlayLeft = false
                overlayRight = false
                if !focusCanvas {
                    showLeft = true
                    showRight = true
                }
            }
            Divider()
            schemeButton("跟随系统", choice: 0)
            schemeButton("浅色", choice: 1)
            schemeButton("深色", choice: 2)
            Divider()
            Button("放大画布") { setZoom(zoom * 1.25) }
            Button("缩小画布") { setZoom(zoom / 1.25) }
            Button("缩放 100%") { setZoom(1) }
        } label: { menuLabel("视图") }
    }

    @ViewBuilder
    private func schemeButton(_ title: String, choice: Int) -> some View {
        Button {
            Haptics.selection()
            schemeChoice = choice
        } label: {
            if schemeChoice == choice {
                Label(title, systemImage: "checkmark")
            } else {
                Text(title)
            }
        }
    }

    private var toolsMenu: some View {
        Menu {
            Button { model.applyRecommendedGrid() } label: {
                Label("按图片比例推荐尺寸", systemImage: "aspectratio")
            }
                .disabled(model.sourceImage == nil || model.busyMessage != nil)
            Menu("留边边色") {
                borderButton("平均色", choice: 0)
                borderButton("黑", choice: 1)
                borderButton("白", choice: 2)
            }
            .disabled(model.adapt != .fit)
            Divider()
            Button("清空已选存档与图片") { model.clearSelectedFiles() }
                .disabled((model.saveLabel == nil && model.sourceImage == nil)
                          || model.busyMessage != nil)
            Button { model.refreshPreview() } label: {
                Label("重新计算预览", systemImage: "arrow.clockwise")
            }
                .disabled(model.sourceImage == nil)
            Divider()
            Button { sheet = .dedup } label: {
                Label("去重说明", systemImage: "square.on.square")
            }
        } label: { menuLabel("工具") }
    }

    @ViewBuilder
    private func borderButton(_ title: String, choice: Int) -> some View {
        Button {
            Haptics.selection()
            model.borderChoice = choice
        } label: {
            if model.borderChoice == choice {
                Label(title, systemImage: "checkmark")
            } else {
                Text(title)
            }
        }
    }

    private var helpMenu: some View {
        Menu {
            Button { sheet = .help } label: {
                Label("使用说明", systemImage: "questionmark.circle")
            }
            Button { sheet = .about } label: {
                Label("关于地图画导入", systemImage: "info.circle")
            }
            Divider()
            Button { sheet = .settings } label: {
                Label("设置", systemImage: "gearshape")
            }
            Button { sheet = .onboarding } label: {
                Label("重看开屏引导", systemImage: "play.circle")
            }
        } label: { menuLabel("帮助") }
    }

    // MARK: 工具栏（实色栏 + 胶囊按钮；导入生成/右面板钮固定在滚动区外）

    private func toolBar(layout: PanelLayout) -> some View {
        let isCompact = layout == .compact
        let btnPad: CGFloat = isCompact ? 12 : 16
        let iconPad: CGFloat = isCompact ? 10 : 14
        return HStack(spacing: isCompact ? 6 : 10) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: isCompact ? 6 : 8) {
                    Button {
                        toggleLeftPanel(layout: layout)
                    } label: {
                        Image(systemName: "sidebar.left")
                    }
                    .buttonStyle(ProButtonStyle(background: toolbarButtonBg,
                                                foreground: .primary,
                                                border: borderColor,
                                                horizontalPadding: iconPad))
                    .accessibilityLabel("左面板（项目）")
                    Button { openSave() } label: {
                        Label("打开存档", systemImage: "archivebox")
                    }
                    .buttonStyle(ProButtonStyle(background: primaryBg,
                                                foreground: .white,
                                                border: .clear,
                                                horizontalPadding: btnPad))
                    Menu {
                        Button { chooseImageFromLibrary() } label: {
                            Label("从应用文件区选择", systemImage: "folder")
                        }
                        Button { choosePhoto() } label: {
                            Label("从相册选择", systemImage: "photo.on.rectangle")
                        }
                        Button { chooseImageFile() } label: {
                            Label("从文件选择", systemImage: "doc")
                        }
                    } label: {
                        Label("选择图片", systemImage: "photo")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(Color.primary)
                            .lineLimit(1)
                            .minimumScaleFactor(0.8)
                            .padding(.horizontal, btnPad)
                            .frame(minHeight: 44)
                            .background(fieldBg, in: Capsule())
                            .overlay(Capsule().stroke(borderColor, lineWidth: 1))
                            .contentShape(Capsule())
                    }
                    Button { model.rotateImage() } label: {
                        Label(model.rotating ? "旋转中…" : "旋转 90°",
                              systemImage: "rotate.right")
                    }
                    .buttonStyle(ProButtonStyle(background: toolbarButtonBg,
                                                foreground: .primary,
                                                border: borderColor,
                                                horizontalPadding: btnPad))
                    .disabled(model.sourceImage == nil || model.rotating
                              || model.busyMessage != nil)
                    Button { saveCopy() } label: {
                        Label("保存副本", systemImage: "square.and.arrow.down")
                    }
                    .buttonStyle(ProButtonStyle(background: toolbarButtonBg,
                                                foreground: .primary,
                                                border: borderColor,
                                                horizontalPadding: btnPad))
                    .disabled(model.result == nil || model.busyMessage != nil)
                    Button { shareOutput() } label: {
                        Label("分享", systemImage: "square.and.arrow.up")
                    }
                    .buttonStyle(ProButtonStyle(background: toolbarButtonBg,
                                                foreground: .primary,
                                                border: borderColor,
                                                horizontalPadding: btnPad))
                    .disabled(model.result == nil || model.busyMessage != nil)
                }
                .padding(.vertical, 2)
                .padding(.horizontal, 2)
            }
            // 导入生成 + 右面板钮固定在滚动区外：iPhone 窄屏不用横滑找
            Button { model.doImport() } label: {
                Label(isCompact ? "导入" : "导入生成",
                      systemImage: "square.grid.3x3.fill")
            }
            .buttonStyle(ProButtonStyle(background: primaryBg,
                                        foreground: .white,
                                        border: .clear,
                                        horizontalPadding: btnPad))
            .disabled(!model.canImport)
            .accessibilityLabel("导入生成")
            Button {
                toggleRightPanel(layout: layout)
            } label: {
                Image(systemName: "sidebar.right")
            }
            .buttonStyle(ProButtonStyle(background: toolbarButtonBg,
                                        foreground: .primary,
                                        border: borderColor,
                                        horizontalPadding: iconPad))
            .accessibilityLabel("右面板（属性）")
            if layout != .compact {
            VStack(alignment: .trailing, spacing: 0) {
                Text("预计增量")
                    .font(.caption2)
                    .foregroundStyle(secondaryText)
                Text(model.estimate < 0 ? "—" : "+\(fmtBytes(model.estimate))")
                    .font(.headline)
                    .foregroundStyle(accent)
                    .lineLimit(1)
            }
            .fixedSize()
            .accessibilityElement(children: .combine)
            .accessibilityLabel(model.estimate < 0
                                ? "预计增量未计算"
                                : "预计增量加 \(fmtBytes(model.estimate))")
            }
        }
        .padding(.horizontal, isCompact ? 8 : 12)
        .padding(.vertical, 6)
        .barSurface(border: borderColor, edge: .bottom)
    }

    // MARK: 主区域：三档布局（内嵌面板 / 抽屉），画布优先

    private func leftPanelVisible(layout: PanelLayout) -> Bool {
        layout.leftInline ? (showLeft && !focusCanvas) : overlayLeft
    }
    private func rightPanelVisible(layout: PanelLayout) -> Bool {
        layout.rightInline ? (showRight && !focusCanvas) : overlayRight
    }
    private func toggleLeftPanel(layout: PanelLayout) {
        Haptics.tap()
        if layout.leftInline {
            focusCanvas = false
            showLeft.toggle()
        } else {
            overlayLeft.toggle()
            if overlayLeft { overlayRight = false }
        }
    }
    private func toggleRightPanel(layout: PanelLayout) {
        Haptics.tap()
        if layout.rightInline {
            focusCanvas = false
            showRight.toggle()
        } else {
            overlayRight.toggle()
            if overlayRight { overlayLeft = false }
        }
    }

    private func mainArea(layout: PanelLayout, size: CGSize) -> some View {
        // 面板宽度随窗口走但有上下限：大 iPad 面板不无限宽，画布吃掉余量；
        // 刚够内嵌时面板收窄，画布不被挤没
        let leftWidth = min(284, max(240, size.width * 0.24))
        let rightWidth = min(324, max(280, size.width * 0.27))
        let showOverlayLeft = !layout.leftInline && !focusCanvas && overlayLeft
        let showOverlayRight = !layout.rightInline && !focusCanvas && overlayRight
        return ZStack {
            HStack(spacing: 10) {
                if layout.leftInline && showLeft && !focusCanvas {
                    leftPanel
                        .frame(width: leftWidth)
                        .frame(maxHeight: .infinity)
                        .cardStyle(border: borderColor)
                }
                canvasArea
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .cardStyle(border: borderColor)
                if layout.rightInline && showRight && !focusCanvas {
                    rightPanel
                        .frame(width: rightWidth)
                        .frame(maxHeight: .infinity)
                        .cardStyle(border: borderColor)
                }
            }
            .padding(10)
            if showOverlayLeft || showOverlayRight {
                // 遮罩只盖主区域，不蔓延到标题/工具/状态栏
                Color.black.opacity(0.28)
                    .onTapGesture {
                        overlayLeft = false
                        overlayRight = false
                    }
                if showOverlayLeft {
                    HStack(spacing: 0) {
                        leftPanel
                            .frame(width: min(320, size.width * 0.88))
                            .frame(maxHeight: .infinity)
                            .cardStyle(border: borderColor)
                            .shadow(color: .black.opacity(0.30), radius: 22, x: 8)
                            .padding(8)
                        Spacer(minLength: 0)
                    }
                    .accessibilityAddTraits(.isModal)
                }
                if showOverlayRight {
                    HStack(spacing: 0) {
                        Spacer(minLength: 0)
                        rightPanel
                            .frame(width: min(340, size.width * 0.90))
                            .frame(maxHeight: .infinity)
                            .cardStyle(border: borderColor)
                            .shadow(color: .black.opacity(0.30), radius: 22, x: -8)
                            .padding(8)
                    }
                    .accessibilityAddTraits(.isModal)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: 左面板：项目树 + 地图块图层格

    private var leftPanel: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Text("项目")
                    .font(.system(.headline, design: .serif).weight(.semibold))
                    .foregroundStyle(secondaryText)
                VStack(alignment: .leading, spacing: 2) {
                    treeRow(icon: "archivebox",
                            text: model.saveLabel.map {
                                "存档  \(splitLabel($0, specCount: 3).name)"
                            } ?? "存档  未选择",
                            highlighted: model.saveLabel != nil) { openSave() }
                    if let label = model.saveLabel {
                        treeChild(splitLabel(label, specCount: 3).spec)
                    }
                    Menu {
                        Button { chooseImageFromLibrary() } label: {
                            Label("从应用文件区选择", systemImage: "folder")
                        }
                        Button { choosePhoto() } label: {
                            Label("从相册选择", systemImage: "photo.on.rectangle")
                        }
                        Button { chooseImageFile() } label: {
                            Label("从文件选择", systemImage: "doc")
                        }
                    } label: {
                        treeLabel(icon: "photo",
                                  text: model.imageLabel.map {
                                      "图片  \(splitLabel($0, specCount: 1).name)"
                                  } ?? "图片  未选择",
                                  highlighted: model.sourceImage != nil)
                    }
                    if let label = model.imageLabel {
                        treeChild(splitLabel(label, specCount: 1).spec)
                    }
                    treeGroupTitle("拼图设置")
                    treeChild("尺寸  \(model.gridW) × \(model.gridH)")
                    treeChild("画质  \(quantLabel(model.quantBits))")
                    treeChild("适配  \(adaptLabel(model.adapt))"
                              + (model.adapt == .fit
                                 ? " · 边色\(borderLabel(model.borderChoice))" : ""))
                    treeChild("背板  \(backingLabel(model.backing))")
                    treeChild(model.presetEnabled
                              ? "背包预置  \(MapArtEngine.InventoryPreset.label(for: model.presetBlockId)) · \(MapArtEngine.InventoryPreset.slotLabel(model.presetSlot)) ×\(model.presetCount)"
                              : "背包预置  关")
                    treeGroupTitle("命名")
                    treeChild("模板  \(model.normalizedTemplateName)")
                    treeChild("画名  \(model.effectiveArtName) \(numberingRange(w: model.gridW, h: model.gridH))")
                }
                Divider().overlay(borderColor)
                Text("图层 / 地图块")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(secondaryText)
                tileGrid
                Text("已选 \(selectedRow)-\(selectedCol)（行-列）· 第 \(selectedRow) 行第 \(selectedCol) 列")
                    .font(.caption)
                    .foregroundStyle(secondaryText)
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .scrollDismissesKeyboard(.interactively)
        .background(panelBg)
    }

    private func treeLabel(icon: String, text: String, highlighted: Bool) -> some View {
        HStack(spacing: 7) {
            Image(systemName: icon)
                .font(.caption)
                .foregroundStyle(highlighted ? accent : secondaryText)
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
        .background(highlighted ? accentBg : Color.clear,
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
                .foregroundStyle(secondaryText)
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
            .foregroundStyle(secondaryText)
            .lineLimit(1)
            .truncationMode(.middle)
            .padding(.leading, 31)
            .frame(maxWidth: .infinity, minHeight: 26, alignment: .leading)
    }

    private var tileGrid: some View {
        let gridSpacing: CGFloat = model.gridW > 10 ? 2 : 4
        let showText = model.gridW <= 6
        let corner: CGFloat = model.gridW > 10 ? 3 : 6
        let columns = Array(repeating: GridItem(.flexible(minimum: 8), spacing: gridSpacing),
                            count: max(1, model.gridW))
        return LazyVGrid(columns: columns, spacing: gridSpacing) {
            ForEach(0..<(model.gridW * model.gridH), id: \.self) { index in
                let col = index % model.gridW + 1
                let row = index / model.gridW + 1
                let selected = col == selectedCol && row == selectedRow
                Button {
                    Haptics.selection()
                    withAnimation(.spring(response: 0.3, dampingFraction: 0.85)) {
                        selectedCol = col
                        selectedRow = row
                    }
                } label: {
                    Group {
                        if model.gridW <= 5 {
                            Text(showText ? "\(row)-\(col)" : "")
                                .font(.system(size: 10, weight: selected ? .bold : .regular))
                                .lineLimit(1)
                                .minimumScaleFactor(0.5)
                                .foregroundStyle(selected ? Color.white : Color.primary)
                                .frame(maxWidth: .infinity, minHeight: 44)
                        } else {
                            Text(showText ? "\(row)-\(col)" : "")
                                .font(.system(size: 9, weight: selected ? .bold : .regular))
                                .lineLimit(1)
                                .minimumScaleFactor(0.5)
                                .foregroundStyle(selected ? Color.white : Color.primary)
                                .frame(maxWidth: .infinity, maxHeight: .infinity)
                                .aspectRatio(1, contentMode: .fit)
                        }
                    }
                    .background(selected ? primaryBg
                                : accent.opacity(0.16 + 0.07 * Double((col + row) % 3)),
                                in: RoundedRectangle(cornerRadius: corner, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: corner, style: .continuous)
                        .stroke(selected ? accent : borderColor,
                                lineWidth: selected ? 2 : (model.gridW > 10 ? 0.5 : 1)))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("地图块 \(row)-\(col)")
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
    }

    // MARK: 中间画布：标尺 + 最近邻预览 + 捏合缩放

    private var canvasArea: some View {
        VStack(spacing: 0) {
            GeometryReader { scrollGeo in
                canvasScroll(size: scrollGeo.size)
                    .frame(width: scrollGeo.size.width, height: scrollGeo.size.height)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            Text(canvasCaption)
                .font(.caption)
                .foregroundStyle(secondaryText)
                .lineLimit(2)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 14)
                .padding(.vertical, 7)
                .barSurface(border: borderColor, edge: .top)
        }
        .background(canvasBg)
    }

    private var canvasCaption: String {
        if model.sourceImage == nil {
            return "打开存档、选择图片后在这里预览拼图 · 默认另外导出，原存档不动"
        }
        if model.saveLabel == nil {
            return "预览与游戏内像素一致 · 最近邻渲染 · 还差一步：打开存档"
        }
        return "预览与游戏内像素一致 · 最近邻渲染 · \(model.gridW) × \(model.gridH) 块 · 每块 128×128 · 点预览选块，捏合缩放"
    }

    @ViewBuilder
    private func canvasScroll(size: CGSize) -> some View {
        if let preview = model.processedImage {
            let pixelW = CGFloat(preview.cgImage?.width ?? model.gridW * 128)
            let pixelH = CGFloat(preview.cgImage?.height ?? model.gridH * 128)
            let aspect = pixelW / max(pixelH, 1)
            // 适配画布（已扣除说明栏，仅留标尺与边距），再乘缩放倍数；超出部分滚动查看。
            let fit = fitSize(aspect: aspect, in: size)
            let displayW = fit.width * zoom
            let displayH = fit.height * zoom
            // 标尺按预览图本身的块数（设置刚改、预览重算中时旧图块数才是真的）
            let previewBlocksW = max(1, Int(pixelW) / 128)
            let previewBlocksH = max(1, Int(pixelH) / 128)
            let needsScroll = zoom > 1.01
                || displayW + 68 > size.width
                || displayH + 58 > size.height
            ScrollView([.horizontal, .vertical], showsIndicators: needsScroll) {
                VStack(alignment: .leading, spacing: 4) {
                    topRuler(width: displayW, blocks: previewBlocksW)
                        .padding(.leading, 32)
                    HStack(alignment: .top, spacing: 4) {
                        leftRuler(height: displayH, blocks: previewBlocksH)
                            .frame(width: 28)
                        previewImage(preview, width: displayW, height: displayH)
                    }
                }
                .padding(.horizontal, 18)
                .padding(.vertical, 16)
                .frame(minWidth: size.width, minHeight: max(0, size.height))
            }
            .scrollDisabled(!needsScroll)
            .simultaneousGesture(magnifyGesture)
        } else if model.sourceImage != nil {
            ScrollView {
            VStack(spacing: 12) {
                if model.busyMessage == nil && !model.rotating {
                    Image(systemName: "exclamationmark.triangle")
                        .font(.system(size: 34))
                        .foregroundStyle(secondaryText)
                    Text("预览还没生成好")
                        .foregroundStyle(secondaryText)
                    Button("重新计算预览") { model.refreshPreview() }
                        .buttonStyle(ProButtonStyle(background: toolbarButtonBg,
                                                    foreground: .primary,
                                                    border: borderColor))
                } else {
                    ProgressView()
                    Text(model.rotating ? "旋转中…" : "预览生成中…")
                        .foregroundStyle(secondaryText)
                }
            }
            .frame(maxWidth: .infinity)
            .padding(24)
            }
        } else {
            emptyCanvas
        }
    }

    /// 预览适配画布的尺寸（留标尺与边距），不含缩放倍数。
    private func fitSize(aspect: CGFloat, in size: CGSize) -> CGSize {
        let availW = max(80, size.width - 72)
        let availH = max(80, size.height - 62)
        var width = min(availW, availH * aspect)
        var height = width / aspect
        if height > availH {
            height = availH
            width = height * aspect
        }
        return CGSize(width: width, height: height)
    }

    private var magnifyGesture: some Gesture {
        MagnifyGesture()
            .onChanged { value in
                zoom = min(4, max(0.5, baseZoom * value.magnification))
            }
            .onEnded { _ in
                baseZoom = zoom
            }
    }

    private func setZoom(_ value: CGFloat) {
        withAnimation(.spring(response: 0.35, dampingFraction: 0.88)) {
            zoom = min(4, max(0.5, value))
        }
        baseZoom = zoom
    }

    private func previewImage(_ image: UIImage, width: CGFloat, height: CGFloat) -> some View {
        // 网格按预览图本身算（像素 = 块数×128）：设置刚改完、预览重算中时，
        // 旧图不能被拉成新比例冒充新设置。
        let pixelW = image.cgImage?.width ?? model.gridW * 128
        let pixelH = image.cgImage?.height ?? model.gridH * 128
        let blocksW = max(1, pixelW / 128)
        let blocksH = max(1, pixelH / 128)
        let cellW = width / CGFloat(blocksW)
        let cellH = height / CGFloat(blocksH)
        return ZStack(alignment: .topLeading) {
            ZStack(alignment: .topLeading) {
                Image(uiImage: image)
                    .interpolation(.none) // 最近邻：像素块分明，与游戏内一致
                    .resizable()
                    .frame(width: width, height: height)
                Canvas { context, canvasSize in
                    let cw = canvasSize.width / CGFloat(blocksW)
                    let ch = canvasSize.height / CGFloat(blocksH)
                    var path = Path()
                    if blocksW > 1 {
                        for i in 1..<blocksW {
                            path.move(to: CGPoint(x: CGFloat(i) * cw, y: 0))
                            path.addLine(to: CGPoint(x: CGFloat(i) * cw, y: canvasSize.height))
                        }
                    }
                    if blocksH > 1 {
                        for i in 1..<blocksH {
                            path.move(to: CGPoint(x: 0, y: CGFloat(i) * ch))
                            path.addLine(to: CGPoint(x: canvasSize.width, y: CGFloat(i) * ch))
                        }
                    }
                    // 白+黑双描边：亮图暗图上网格都看得见
                    context.stroke(path, with: .color(.black.opacity(0.55)), lineWidth: 3)
                    context.stroke(path, with: .color(.white.opacity(0.85)), lineWidth: 1.5)
                }
                .frame(width: width, height: height)
            }
            .clipShape(RoundedRectangle(cornerRadius: 4))
            .overlay(RoundedRectangle(cornerRadius: 4).stroke(borderColor, lineWidth: 1))
            if selectedCol <= blocksW && selectedRow <= blocksH {
                Rectangle()
                    .strokeBorder(Color.white.opacity(0.95), lineWidth: 4)
                    .overlay(Rectangle().strokeBorder(accent, lineWidth: 2))
                    .frame(width: cellW, height: cellH)
                    .offset(x: CGFloat(selectedCol - 1) * cellW,
                            y: CGFloat(selectedRow - 1) * cellH)
                    .allowsHitTesting(false)
            }
        }
        .frame(width: width, height: height)
        .contentShape(Rectangle())
        .onTapGesture(coordinateSpace: .local) { location in
            Haptics.selection()
            // 预览还是旧块数时也不能选出当前网格之外的块
            let maxCol = min(blocksW, max(1, model.gridW))
            let maxRow = min(blocksH, max(1, model.gridH))
            withAnimation(.spring(response: 0.3, dampingFraction: 0.85)) {
                selectedCol = min(maxCol, max(1, Int(location.x / max(cellW, 1)) + 1))
                selectedRow = min(maxRow, max(1, Int(location.y / max(cellH, 1)) + 1))
            }
        }
        .accessibilityLabel("拼图预览，\(blocksW) 列 \(blocksH) 行")
    }

    /// 顶部标尺：刻度按块，数字标块序号（0 起，与预览图一致）。
    private func topRuler(width: CGFloat, blocks: Int) -> some View {
        let blocks = max(1, blocks)
        let labelStep = blocks > 12 ? 4 : (blocks > 6 ? 2 : 1)
        return ZStack(alignment: .topLeading) {
            ForEach(0...blocks, id: \.self) { i in
                let x = width * CGFloat(i) / CGFloat(blocks)
                Rectangle()
                    .fill(Color.primary.opacity(0.6))
                    .frame(width: 1, height: i % labelStep == 0 ? 9 : 5)
                    .offset(x: x - 0.5, y: 13)
                if i % labelStep == 0 || i == blocks {
                    Text("\(i)")
                        .font(.system(size: 10))
                        .lineLimit(1)
                        .minimumScaleFactor(0.75)
                        .foregroundStyle(Color.primary.opacity(0.6))
                        .frame(width: 24, alignment: .center)
                        .offset(x: x - 12, y: 0)
                }
            }
        }
        .frame(width: width, height: 22, alignment: .topLeading)
        .accessibilityHidden(true)
    }

    /// 左侧标尺：刻度按行。
    private func leftRuler(height: CGFloat, blocks: Int) -> some View {
        let blocks = max(1, blocks)
        let labelStep = blocks > 12 ? 4 : (blocks > 6 ? 2 : 1)
        return ZStack(alignment: .topLeading) {
            ForEach(0...blocks, id: \.self) { i in
                let y = height * CGFloat(i) / CGFloat(blocks)
                Rectangle()
                    .fill(Color.primary.opacity(0.6))
                    .frame(width: i % labelStep == 0 ? 9 : 5, height: 1)
                    .offset(x: 19, y: y - 0.5)
                if i % labelStep == 0 || i == blocks {
                    Text("\(i)")
                        .font(.system(size: 10))
                        .lineLimit(1)
                        .minimumScaleFactor(0.75)
                        .foregroundStyle(Color.primary.opacity(0.6))
                        .frame(width: 18, alignment: .trailing)
                        .offset(x: 0, y: y - 6)
                }
            }
        }
        .frame(width: 28, height: height, alignment: .topLeading)
        .accessibilityHidden(true)
    }

    private var emptyCanvas: some View {
        // 大字号/矮窗口时整卡可滚动，不溢出画布
        ScrollView { emptyCanvasCard }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var emptyCanvasCard: some View {
        VStack(spacing: 14) {
            Image(systemName: "map")
                .font(.system(size: 44))
                .foregroundStyle(accent.opacity(0.75))
                .accessibilityHidden(true)
            Text("还没有图片")
                .font(.headline)
            Text("1. 打开存档（网易加密 / 解密 zip / .mcworld 都行，加密的自动解密）\n2. 选择要拼成地图画的图片\n3. 在右面板调尺寸、画质、命名，点「导入生成」")
                .font(.footnote)
                .foregroundStyle(secondaryText)
                .multilineTextAlignment(.center)
            // 窄屏 / 大字号时两按钮上下排，不挤爆
            VStack(spacing: 10) { emptyCanvasButtons }
            if model.saveLabel != nil {
                Label("存档已载入，就差图片了", systemImage: "checkmark.circle.fill")
                    .font(.footnote.weight(.medium))
                    .foregroundStyle(accent)
            }
        }
        .padding(28)
        .frame(maxWidth: 460)
        .background(panelBg,
                    in: RoundedRectangle(cornerRadius: 24, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 24, style: .continuous)
            .strokeBorder(secondaryText.opacity(0.40),
                          style: StrokeStyle(lineWidth: 1.5, dash: [7, 6])))
        .shadow(color: .black.opacity(0.10), radius: 14, y: 5)
        .padding(20)
    }

    @ViewBuilder
    private var emptyCanvasButtons: some View {
        Button { openSave() } label: {
            Label(model.saveLabel == nil ? "打开存档" : "换一个存档",
                  systemImage: "archivebox")
        }
        .buttonStyle(ProButtonStyle(background: primaryBg,
                                    foreground: .white,
                                    border: .clear))
        Menu {
            Button { chooseImageFromLibrary() } label: {
                Label("从应用文件区选择", systemImage: "folder")
            }
            Button { choosePhoto() } label: {
                Label("从相册选择", systemImage: "photo.on.rectangle")
            }
            Button { chooseImageFile() } label: {
                Label("从文件选择", systemImage: "doc")
            }
        } label: {
            Label("选择图片", systemImage: "photo")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(Color.primary)
                .lineLimit(1)
                .padding(.horizontal, 16)
                .frame(minHeight: 44)
                .background(fieldBg, in: Capsule())
                .overlay(Capsule().stroke(borderColor, lineWidth: 1))
                .contentShape(Capsule())
        }
    }

    // MARK: 右属性面板

    private var rightPanel: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                Text("属性")
                    .font(.system(.headline, design: .serif).weight(.semibold))
                    .foregroundStyle(secondaryText)
                propertyRow("宽（块）") { compactStepper(value: $model.gridW, label: "宽") }
                propertyRow("宽滑杆") {
                    Slider(value: Binding(
                        get: { Double(model.gridW) },
                        set: { model.gridW = Int($0.rounded()) }),
                           in: 1...16, step: 1)
                        .tint(accent)
                        .frame(minHeight: 44)
                        .accessibilityLabel("宽滑杆")
                        .accessibilityValue("\(model.gridW) 块")
                }
                propertyRow("高（块）") { compactStepper(value: $model.gridH, label: "高") }
                segmentedRow("画质", selection: $model.quantBits,
                             options: [(8, "原图"), (5, "均衡"), (4, "省体积")],
                             caption: quantLabel(model.quantBits))
                segmentedRow("适配", selection: $model.adapt,
                             options: [(AdaptMode.crop, "裁剪"),
                                       (AdaptMode.fit, "留边"),
                                       (AdaptMode.stretch, "拉伸")])
                if model.adapt == .fit {
                    segmentedRow("边色", selection: $model.borderChoice,
                                 options: [(0, "平均色"), (1, "黑"), (2, "白")])
                }
                segmentedRow("背板", selection: $model.backing,
                             options: [(MapArtEngine.Backing.smoothStone, "平滑石头"),
                                       (MapArtEngine.Backing.quartz, "石英块"),
                                       (MapArtEngine.Backing.none, "无")])
                propertyRow("模板名") {
                    TextField("mapart:海报1", text: $model.templateName)
                        .textFieldStyle(.plain)
                        .font(.callout)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                        .submitLabel(.done)
                        .onChange(of: model.templateName) { _, value in
                            if value.count > 256 {
                                model.templateName = String(value.prefix(256))
                            }
                        }
                        .padding(.horizontal, 12)
                        .frame(minHeight: 44)
                        .background(fieldBg, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .stroke(borderColor, lineWidth: 1))
                }
                if let nameError = model.templateNameError {
                    panelNote(nameError, color: dangerText)
                } else if model.pendingMatches {
                    panelNote("已写入存档副本，再点导入只重新打包", color: secondaryText)
                } else if model.templateNameTaken {
                    panelNote("存档里已有同名模板，换个名字", color: dangerText)
                }
                propertyRow("地图画名") {
                    TextField("海报1", text: $model.artName)
                        .textFieldStyle(.plain)
                        .font(.callout)
                        .autocorrectionDisabled()
                        .submitLabel(.done)
                        .onChange(of: model.artName) { _, value in
                            if value.count > 256 {
                                model.artName = String(value.prefix(256))
                            }
                        }
                        .padding(.horizontal, 12)
                        .frame(minHeight: 44)
                        .background(fieldBg, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .stroke(borderColor, lineWidth: 1))
                }
                panelNote("每张自动编号 \(numberingRange(w: model.gridW, h: model.gridH))（行-列）",
                          color: secondaryText)
                if let nameError = model.artNameError {
                    panelNote(nameError, color: dangerText)
                }
                presetSection
                propertyRow("预计增量") {
                    readOnlyField(model.sourceImage == nil ? "—"
                                  : model.estimate < 0 ? "计算中…"
                                  : "+\(fmtBytes(model.estimate))"
                                  + (model.backing == .none ? "" : "（含背板）"))
                }
                propertyRow("实际增量") {
                    readOnlyField(model.result.map { "+\(fmtBytes($0.dbDeltaBytes))" } ?? "—")
                }
                if let result = model.result {
                    panelNote("地图记录：新建 \(result.newMapCount) 条 · 复用 \(result.reusedMapCount) 条",
                              color: secondaryText)
                    if result.inventoryPreset.enabled {
                        panelNote("背包预置：\(result.inventoryPreset.summary)",
                                  color: result.inventoryPreset.applied
                                      ? secondaryText : amberText)
                    }
                }
                if let missing = missingHint {
                    Text(missing)
                        .font(.footnote.weight(.medium))
                        .foregroundStyle(amberText)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(10)
                        .background(amberBg, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                }
                Button { model.doImport() } label: {
                    Label("导入生成", systemImage: "square.grid.3x3.fill")
                }
                .buttonStyle(ProButtonStyle(background: primaryBg,
                                            foreground: .white,
                                            border: .clear,
                                            fillWidth: true))
                .disabled(!model.canImport)
                Button { saveCopy() } label: {
                    Label(model.exportSaved ? "已保存副本（可再保存）" : "保存副本",
                          systemImage: "square.and.arrow.down")
                }
                .buttonStyle(ProButtonStyle(background: toolbarButtonBg,
                                            foreground: .primary,
                                            border: borderColor,
                                            fillWidth: true))
                .disabled(model.result == nil || model.busyMessage != nil)
                if model.result != nil {
                    Button { sheet = .done } label: {
                        Label("查看完成信息", systemImage: "checkmark.circle")
                    }
                        .buttonStyle(ProButtonStyle(background: toolbarButtonBg,
                                                    foreground: .primary,
                                                    border: borderColor,
                                                    fillWidth: true))
                }
                Text("导入只写存档副本。完成页可选导出格式（网易加密 / 解密 zip / .mcworld，默认跟随导入格式）；默认另外导出、原存档不动，应用文件区的存档也可直接注入（先备份 .bak）。")
                    .font(.caption)
                    .foregroundStyle(secondaryText)
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .scrollDismissesKeyboard(.interactively)
        .background(panelBg)
        .animation(.spring(response: 0.35, dampingFraction: 0.88),
                   value: model.adapt)
    }

    // MARK: 背包预置方块（设置区卡片，预览同款：胶囊选方块 +
    // 36 格点选；组件写法与本页现有行一致，不引入已回退的
    // 闪退嫌疑组件）

    /// 胶囊短名（预览口径）：连锁/循环去掉「方块」才不截断。
    private func presetCapsuleLabel(
        _ block: MapArtEngine.InventoryPreset.HiddenBlock) -> String {
        switch block.id {
        case "minecraft:chain_command_block": return "连锁命令"
        case "minecraft:repeating_command_block": return "循环命令"
        default: return block.label
        }
    }

    private var presetBlockRows:
        [[MapArtEngine.InventoryPreset.HiddenBlock]] {
        let blocks = MapArtEngine.InventoryPreset.hiddenBlocks
        return stride(from: 0, to: blocks.count, by: 3).map {
            Array(blocks[$0..<min($0 + 3, blocks.count)])
        }
    }

    /// 结构名输入框绑定：跟随时显示本次模板名，手改即切不跟随。
    private var presetStructureBinding: Binding<String> {
        Binding(
            get: { model.effectivePresetStructureName },
            set: { newValue in
                model.presetStructureFollowsTemplate = false
                model.presetStructureName = String(newValue.prefix(256))
            })
    }

    private var presetSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .center, spacing: 10) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("背包预置方块")
                        .font(.subheadline.weight(.semibold))
                    Text("开启后导入时写入玩家背包，默认关")
                        .font(.caption)
                        .foregroundStyle(secondaryText)
                }
                Spacer(minLength: 0)
                Toggle("背包预置方块", isOn: $model.presetEnabled)
                    .labelsHidden()
                    .frame(minWidth: 51, minHeight: 44)
                    .accessibilityLabel("背包预置方块开关")
            }
            if model.presetEnabled {
                presetEnabledBody
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(toolbarButtonBg,
                    in: RoundedRectangle(cornerRadius: 16,
                                         style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous)
            .stroke(borderColor, lineWidth: 1))
    }

    @ViewBuilder
    private var presetEnabledBody: some View {
        Text("方块类型")
            .font(.footnote.weight(.semibold))
            .foregroundStyle(secondaryText)
        VStack(spacing: 6) {
            ForEach(Array(presetBlockRows.enumerated()),
                    id: \.offset) { _, row in
                HStack(spacing: 6) {
                    ForEach(row, id: \.id) { block in
                        Button {
                            Haptics.selection()
                            model.presetBlockId = block.id
                        } label: {
                            Text(presetCapsuleLabel(block))
                                .font(.footnote.weight(.semibold))
                                .lineLimit(1)
                                .minimumScaleFactor(0.75)
                                .frame(maxWidth: .infinity, minHeight: 44)
                        }
                        .buttonStyle(ProButtonStyle(
                            background: model.presetBlockId == block.id
                                ? primaryBg : fieldBg,
                            foreground: model.presetBlockId == block.id
                                ? .white : .primary,
                            border: borderColor, horizontalPadding: 4))
                        .accessibilityLabel(
                            "\(block.label)（\(block.id)）")
                        .accessibilityAddTraits(
                            model.presetBlockId == block.id
                                ? .isSelected : [])
                    }
                    ForEach(0..<(3 - row.count), id: \.self) { _ in
                        Color.clear
                            .frame(maxWidth: .infinity, minHeight: 44)
                    }
                }
            }
        }
        if model.presetBlockId == "minecraft:structure_block" {
            VStack(alignment: .leading, spacing: 6) {
                Text("结构名（默认填本次模板名）")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(secondaryText)
                TextField("mapart:海报1", text: presetStructureBinding)
                    .textFieldStyle(.plain)
                    .font(.callout)
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
                    .submitLabel(.done)
                    .padding(.horizontal, 12)
                    .frame(minHeight: 44)
                    .background(fieldBg,
                                in: RoundedRectangle(cornerRadius: 12,
                                                     style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 12,
                                              style: .continuous)
                        .stroke(borderColor, lineWidth: 1))
                HStack(spacing: 10) {
                    Text("跟随模板名")
                        .font(.footnote)
                        .foregroundStyle(secondaryText)
                    Spacer(minLength: 0)
                    Toggle("跟随模板名",
                           isOn: $model.presetStructureFollowsTemplate)
                        .labelsHidden()
                        .frame(minWidth: 51, minHeight: 44)
                        .accessibilityLabel("结构名跟随模板名开关")
                }
                if let nameError = model.presetStructureNameError {
                    Text(nameError)
                        .font(.caption)
                        .foregroundStyle(dangerText)
                }
                Text("预填加载模式，尺寸 \(model.backing == .none ? 1 : 2)×\(model.gridH)×\(model.gridW)（厚×行×列，含背板时厚 2），放下就能加载整面墙。")
                    .font(.caption)
                    .foregroundStyle(secondaryText)
            }
        }
        propertyRow("数量") {
            compactStepper(value: $model.presetCount, label: "数量",
                           maxValue: 64, unit: "个")
        }
        VStack(alignment: .leading, spacing: 6) {
            Text("放进哪一格（点选，背包满也替换该格）")
                .font(.footnote.weight(.semibold))
                .foregroundStyle(secondaryText)
            Text("上 27 格是背包，下 9 格是快捷栏；格子可左右滑动。")
                .font(.caption)
                .foregroundStyle(secondaryText)
            presetSlotGrid
        }
        VStack(alignment: .leading, spacing: 4) {
            Text("\(MapArtEngine.InventoryPreset.slotLabel(model.presetSlot)) · 该格原物品会被替换掉")
                .font(.footnote.weight(.semibold))
            Text("生存模式需创造 / OP 才能使用这些方块。存档没有玩家记录时会跳过预置，导入照常。")
                .font(.caption)
        }
        .foregroundStyle(amberText)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(10)
        .background(amberBg,
                    in: RoundedRectangle(cornerRadius: 12,
                                         style: .continuous))
    }

    /// 36 格点选：每格 44×44pt 命中区，9 列在窄面板里横向
    /// 滚动（不把格子压到 44pt 以下），选中格深橙显方块简称。
    private var presetSlotGrid: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: true) {
                VStack(alignment: .leading, spacing: 6) {
                    presetSlotRow(Array(9..<18))
                    presetSlotRow(Array(18..<27))
                    presetSlotRow(Array(27..<36))
                    Divider().overlay(borderColor)
                    presetSlotRow(Array(0..<9))
                }
                .padding(.vertical, 2)
                .padding(.bottom, 4)
            }
            .onAppear {
                let col = model.presetSlot % 9
                let anchor: UnitPoint = col <= 2 ? .leading : (col >= 6 ? .trailing : .center)
                proxy.scrollTo(model.presetSlot, anchor: anchor)
            }
            .onChange(of: model.presetSlot) { _, slot in
                let col = slot % 9
                let anchor: UnitPoint = col <= 2 ? .leading : (col >= 6 ? .trailing : .center)
                proxy.scrollTo(slot, anchor: anchor)
            }
        }
    }

    private func presetSlotRow(_ slots: [Int]) -> some View {
        HStack(spacing: 6) {
            ForEach(slots, id: \.self) { slot in
                Button {
                    Haptics.selection()
                    model.presetSlot = slot
                } label: {
                    Text(model.presetSlot == slot
                         ? MapArtEngine.InventoryPreset.shortLabel(
                            for: model.presetBlockId)
                         : "\(slot)")
                        .font(model.presetSlot == slot
                              ? .subheadline.weight(.bold)
                              : .footnote)
                        .foregroundStyle(model.presetSlot == slot
                                         ? Color.white : secondaryText)
                        .frame(width: 44, height: 44)
                        .background(model.presetSlot == slot
                                    ? primaryBg : fieldBg,
                                    in: RoundedRectangle(cornerRadius: 10,
                                                         style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 10,
                                                  style: .continuous)
                            .stroke(borderColor, lineWidth: 1))
                        .contentShape(RoundedRectangle(cornerRadius: 10,
                                                       style: .continuous))
                }
                .buttonStyle(.plain)
                .id(slot)
                .accessibilityLabel(
                    MapArtEngine.InventoryPreset.slotLabel(slot))
                .accessibilityAddTraits(model.presetSlot == slot
                                        ? .isSelected : [])
            }
        }
    }

    private var missingHint: String? {
        if model.busyMessage != nil { return nil }
        var missing: [String] = []
        if model.saveLabel == nil { missing.append("打开存档") }
        if model.sourceImage == nil { missing.append("选择图片") }
        if !missing.isEmpty {
            return "还差：" + missing.joined(separator: "、") + "，齐了就能导入生成。"
        }
        if model.rotating { return "正在旋转图片，等一下再导入。" }
        if !model.previewReady { return "预览计算中，算好就能导入生成。" }
        return nil
    }

    private func propertyRow<Content: View>(_ label: String,
                                            @ViewBuilder content: () -> Content) -> some View {
        // 辅助功能大字号时标签改到控件上方，不把控件挤没
        Group {
        if dynamicTypeSize >= .accessibility1 {
            VStack(alignment: .leading, spacing: 6) {
                Text(label)
                    .font(.footnote)
                    .foregroundStyle(secondaryText)
                content()
                    .frame(maxWidth: .infinity)
            }
        } else {
            HStack(spacing: 10) {
                Text(label)
                    .font(.footnote)
                    .foregroundStyle(secondaryText)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                    .frame(width: 62, alignment: .leading)
                content()
                    .frame(maxWidth: .infinity)
            }
        }
        }
    }

    /// 系统分段控件行：标签在上、分段在下，iOS 设置风。
    private func segmentedRow<T: Hashable>(_ label: String,
                                           selection: Binding<T>,
                                           options: [(T, String)],
                                           caption: String? = nil,
                                           unselectedBg: Color? = nil) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Text(label)
                    .font(.footnote)
                    .foregroundStyle(secondaryText)
                if let caption {
                    Text(caption)
                        .font(.caption)
                        .foregroundStyle(secondaryText)
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
            }
            HStack(spacing: 6) {
                ForEach(options, id: \.1) { option in
                    Button {
                        Haptics.selection()
                        selection.wrappedValue = option.0
                    } label: {
                        Text(option.1)
                            .font(.subheadline.weight(.semibold))
                            .lineLimit(1)
                            .minimumScaleFactor(0.8)
                            .frame(maxWidth: .infinity, minHeight: 44)
                    }
                    .buttonStyle(ProButtonStyle(
                        background: selection.wrappedValue == option.0
                            ? primaryBg : (unselectedBg ?? fieldBg),
                        foreground: selection.wrappedValue == option.0 ? .white : .primary,
                        border: borderColor, horizontalPadding: 6))
                }
            }
            .padding(4)
            .background(fieldBg, in: Capsule())
            .overlay(Capsule().stroke(borderColor, lineWidth: 1))
        }
    }

    private func panelNote(_ text: String, color: Color) -> some View {
        Text(text)
            .font(.caption)
            .foregroundStyle(color)
            .padding(.leading, dynamicTypeSize >= .accessibility1 ? 0 : 72)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func readOnlyField(_ text: String) -> some View {
        Text(text)
            .font(.footnote.weight(.medium))
            .lineLimit(1)
            .minimumScaleFactor(0.8)
            .padding(.horizontal, 10)
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .background(fieldBg, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    /// 宽/高步进：− 数值 ＋，1…16，到界禁用（44pt 命中，比系统 Stepper 好按）。
    private func compactStepper(value: Binding<Int>, label: String,
                                maxValue: Int = 16,
                                unit: String = "块") -> some View {
        HStack(spacing: 6) {
            Button {
                Haptics.selection()
                value.wrappedValue = max(1, value.wrappedValue - 1)
            } label: {
                Image(systemName: "minus")
                    .font(.subheadline.weight(.semibold))
                    .frame(width: 44, height: 44)
            }
            .buttonStyle(ProButtonStyle(background: fieldBg,
                                        foreground: .primary,
                                        border: borderColor,
                                        horizontalPadding: 0))
            .disabled(value.wrappedValue <= 1)
            .accessibilityLabel("\(label)减少")
            Text("\(value.wrappedValue)")
                .font(.headline)
                .frame(maxWidth: .infinity, minHeight: 44)
                .background(fieldBg, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .accessibilityLabel("\(label) \(value.wrappedValue) \(unit)")
            Button {
                Haptics.selection()
                value.wrappedValue = min(maxValue, value.wrappedValue + 1)
            } label: {
                Image(systemName: "plus")
                    .font(.subheadline.weight(.semibold))
                    .frame(width: 44, height: 44)
            }
            .buttonStyle(ProButtonStyle(background: fieldBg,
                                        foreground: .primary,
                                        border: borderColor,
                                        horizontalPadding: 0))
            .disabled(value.wrappedValue >= maxValue)
            .accessibilityLabel("\(label)增加")
        }
    }

    // MARK: 底部状态栏

    private func statusBar(layout: PanelLayout) -> some View {
        HStack(spacing: 8) {
            Text(statusText)
                .font(.caption)
                .lineLimit(1)
                .truncationMode(.tail)
            Spacer(minLength: 8)
            Text("缩放 \(Int((zoom * 100).rounded()))%")
                .font(.caption)
                .foregroundStyle(secondaryText)
                .fixedSize()
            Text("坐标 \(selectedRow),\(selectedCol)")
                .font(.caption)
                .foregroundStyle(secondaryText)
                .fixedSize()
            if layout != .compact {
                Text("v\(MapArtModel.appVersion)")
                    .font(.caption)
                    .foregroundStyle(secondaryText)
                    .fixedSize()
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 6)
        .frame(minHeight: 34)
        .barSurface(border: borderColor, edge: .top)
    }

    private var statusText: String {
        if let message = model.busyMessage {
            return "忙碌 · \(message)"
        }
        var parts = ["就绪"]
        if model.saveLabel != nil { parts.append("存档已载入") }
        parts.append("\(model.gridW * model.gridH) 块地图")
        if let result = model.result {
            parts.append("去重后新增 \(result.newMapCount) 块 · 复用 \(result.reusedMapCount) 块")
        } else if model.estimate >= 0 {
            parts.append("预计 +\(fmtBytes(model.estimate))")
        }
        return parts.joined(separator: " · ")
    }

    // MARK: 完成信息 / 说明弹窗（内容与旧完成页一致，不丢）

    @ViewBuilder
    private func sheetContent(_ item: InfoSheet) -> some View {
        switch item {
        case .done: doneSheet
        case .help:
            infoSheet(title: "使用说明", body: helpText)
        case .about:
            infoSheet(title: "关于地图画导入",
                      body: "地图画导入 v\(MapArtModel.appVersion)\n\n把图片拼成地图画墙，写入存档副本，生成结构模板，进游戏用结构方块一次加载整面墙。\n\n三种格式都能打开：网易加密存档（自动解密）、解密 zip、国际版 .mcworld；完成页导出三选一，默认跟随导入格式。默认另外导出、原存档不动；从应用文件区打开的存档可直接注入（先备份 .bak、失败回滚）。")
        case .estimate:
            infoSheet(title: "预计增量说明", body: estimateText)
        case .dedup:
            infoSheet(title: "去重说明", body: dedupText)
        case .onboarding: onboardingSheet
        case .settings: settingsSheet
        case .browserOpenSave:
            FileBrowserView(mode: .openSave, lastDir: browserLastDir,
                            onOpen: { url in
                                sheet = nil
                                model.openLibrarySave(url: url)
                            },
                            onClose: { sheet = nil })
        case .browserOpenImage:
            FileBrowserView(mode: .openImage, lastDir: browserLastDir,
                            onOpen: { url in
                                sheet = nil
                                model.openLibraryImage(url: url)
                            },
                            onClose: { sheet = nil })
        case .browserSave:
            FileBrowserView(mode: .saveCopy, lastDir: browserLastDir,
                            saveSource: model.outputURL,
                            onSaved: { model.exportSaved = true },
                            onSaveToFilesApp: { saveCopyToFilesApp() },
                            onShare: { shareOutput() },
                            onClose: { sheet = nil })
        }
    }

    private var helpText: String {
        """
        1. 打开存档：网易加密存档、解密 zip、国际版 .mcworld 三种都能直接选，按 db 魔数自动识别，网易加密的自动解密（不用先用存档解密）。「打开存档」是应用文件区浏览器（导入过的存档都在里面）；第一次导入外部存档用「文件 → 从文件 App 打开存档」。导入只写副本，导入的副本会存进应用文件区方便下次打开。
        2. 选择图片：应用文件区、相册或文件都可以；图存反了用「旋转 90°」。
        3. 右面板调宽/高（各 1…16 块）、画质、适配、背板，填模板名和地图画名。预览就是游戏内像素（最近邻渲染），点预览或左面板图层格可以选块，捏合缩放画布。需要的话打开「背包预置方块」（默认关）：选隐藏方块、数量和放进背包哪一格，导入时替换塞进玩家背包（该格原物品会被替换掉）；选结构方块时结构名默认跟随本次模板名、预填加载模式和尺寸，进游戏拿出来放下就能加载。存档没有玩家记录时会跳过预置，导入照常，完成页会写明。
        4. 点「导入生成」，完成页选导出格式（网易加密版 / 解密 zip / 国际版 .mcworld，默认跟随导入格式）和写到哪里：默认另外导出（原存档不动，保存到应用文件区「导出」或文件 App，或分享）；从应用文件区打开的存档可直接注入写回原文件（二次确认，注入前自动备份 .bak、校验后原子替换、失败回滚，完成页可恢复备份），外部打开的存档只能另外导出。进游戏用结构方块填模板名加载整面墙（开了背包预置且成功时，背包里已经有预填好的结构方块）。

        文件浏览器：iOS 沙盒限制，只能浏览应用自己的文件区（应用文件区 / 导入的存档 / 导入的图片 / 导出 / 临时区），不能像电脑那样浏览整个设备；外部文件先经系统选择器导入一次，之后都在应用文件区里。

        注意：先在空地试加载确认朝向再正式放，生成位置错了会覆盖那里的方块，游戏里没有撤销；结构方块需要创造 / OP 才能拿。

        界面：标题栏 — 收起左右面板、▢ 专注画布、✕ 清空项目；窄屏用工具栏两侧按钮或「视图」菜单开合面板；深浅色在「视图」菜单切换。拼图设置和命名会自动记住，关掉 App 重开还在（已选存档/图片要重新选，导入过的副本在应用文件区里）。

        图片带透明区域时，透明处导入后会变成黑色（地图画没有透明像素），预览里看到的就是最终效果。

        说明：为排查 iOS 26 启动闪退，当前版本暂未启用外接键盘快捷键与键盘「完成」栏；输入框可通过下滑页面收起键盘。
        """
    }

    private var estimateText: String {
        let current = model.estimate >= 0
            ? "当前设置预计增量 +\(fmtBytes(model.estimate))\(model.backing == .none ? "" : "（含背板）")。"
            : "选好图片后这里会按当前设置算预计增量。"
        return """
        \(current)

        预计增量是导入后存档大约变大的体积，导入前先算体积账：块数越多越大；画质越低（4bit 省体积）每块越小；带背板会多一块结构体积；画面相同的地图块会去重复用，不重复占地方（见「工具 → 去重说明」）。

        这是估算，导入完成后的实际增量会显示在右面板和完成信息里，可以对照。
        """
    }

    private var dedupText: String {
        var text = """
        地图画的每一块都是一条地图记录。画面完全相同的块（比如大片纯色、重复图案）只写一条记录，其余块复用它，所以实际新增的记录数常常比块数少，存档增量也更小。

        导入完成后，右面板、状态栏和完成信息都会显示「新建 / 复用」各多少条。
        """
        if let result = model.result {
            text += "\n\n上次导入：新建 \(result.newMapCount) 条 · 复用 \(result.reusedMapCount) 条。"
        }
        return text
    }

    // MARK: 开屏引导三帧（首次只看一遍，设置可重看）

    private var onboardingSheet: some View {
        ZStack {
            windowBg.ignoresSafeArea()
            OrangeLinesView().ignoresSafeArea()
            VStack(spacing: 16) {
                TabView {
                    onboardingPage(title: "地图画导入",
                                   body: "网易加密、解密 zip、.mcworld\n三种存档自动识别，加密自动解密")
                    onboardingPage(title: "拼成一面墙",
                                   body: "相同地图块只写一次，省体积\n背板可选，模板名进游戏填")
                    onboardingPage(title: "挂进存档",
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
                .buttonStyle(ProButtonStyle(background: primaryBg,
                                            foreground: .white,
                                            border: .clear,
                                            fillWidth: true))
                .padding(.horizontal, 24)
                .padding(.bottom, 24)
            }
        }
        .presentationDetents([.large])
        .presentationDragIndicator(.visible)
        .presentationCornerRadius(24)
        .interactiveDismissDisabled(!onboardingSeen)
    }

    private func onboardingPage(title: String, body: String) -> some View {
        VStack(spacing: 12) {
            Spacer()
            Text(title)
                .font(.system(.largeTitle, design: .serif).weight(.semibold))
            Text(body)
                .font(.callout)
                .foregroundStyle(secondaryText)
                .multilineTextAlignment(.center)
                .lineSpacing(5)
            Spacer()
            Spacer()
        }
        .padding(.horizontal, 32)
    }

    // MARK: 设置（深浅、重看引导、说明、版本）

    private var settingsSheet: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    Text("外观")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(secondaryText)
                    segmentedRow("深浅模式",
                                 selection: $schemeChoice,
                                 options: [(0, "跟随系统"), (1, "浅色"),
                                           (2, "深色")])
                    Text("引导")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(secondaryText)
                    Button {
                        sheet = nil
                        DispatchQueue.main.asyncAfter(
                            deadline: .now() + 0.45) {
                            sheet = .onboarding
                        }
                    } label: {
                        Label("重看开屏引导", systemImage: "play.circle")
                    }
                    .buttonStyle(ProButtonStyle(
                        background: toolbarButtonBg, foreground: .primary,
                        border: borderColor, fillWidth: true))
                    Button {
                        sheet = nil
                        DispatchQueue.main.asyncAfter(
                            deadline: .now() + 0.45) {
                            sheet = .help
                        }
                    } label: {
                        Label("使用说明", systemImage: "questionmark.circle")
                    }
                    .buttonStyle(ProButtonStyle(
                        background: toolbarButtonBg, foreground: .primary,
                        border: borderColor, fillWidth: true))
                    Button {
                        sheet = nil
                        DispatchQueue.main.asyncAfter(
                            deadline: .now() + 0.45) {
                            sheet = .about
                        }
                    } label: {
                        Label("关于地图画导入", systemImage: "info.circle")
                    }
                    .buttonStyle(ProButtonStyle(
                        background: toolbarButtonBg, foreground: .primary,
                        border: borderColor, fillWidth: true))
                    Text("地图画导入 v\(MapArtModel.appVersion)")
                        .font(.caption)
                        .foregroundStyle(secondaryText)
                        .frame(maxWidth: .infinity, alignment: .center)
                }
                .padding(24)
            }
            .background(panelBg)
            .navigationTitle("设置")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("关闭") { sheet = nil }
                }
            }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
        .presentationCornerRadius(24)
    }

    private func infoSheet(title: String, body: String) -> some View {
        NavigationStack {
            ScrollView {
                Text(body)
                    .font(.callout)
                    .lineSpacing(5)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(20)
            }
            .background(panelBg)
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("关闭") { sheet = nil }
                }
            }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
        .presentationCornerRadius(24)
    }

    private var doneSheet: some View {
        let innerUnselectedBg: Color = panelBg
        let isInjectMode = model.writeMode == .inject
        return NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    VStack(spacing: 10) {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.system(size: 56))
                            .foregroundStyle(accent)
                        Text("地图画已写入")
                            .font(.title2.weight(.bold))
                        Text("模板名（进游戏填这个）")
                            .font(.footnote).foregroundStyle(secondaryText)
                        Text(model.result?.templateName ?? model.normalizedTemplateName)
                            .font(.title.weight(.bold))
                            .foregroundStyle(accent)
                            .multilineTextAlignment(.center)
                            .lineLimit(3)
                            .minimumScaleFactor(0.6)
                    }
                    .padding(20)
                    .frame(maxWidth: .infinity)
                    .background(accentBg, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                    Button { model.copyTemplateName() } label: {
                        Label(model.copied ? "已复制模板名" : "复制模板名",
                              systemImage: model.copied ? "checkmark" : "doc.on.doc")
                    }
                    .buttonStyle(ProButtonStyle(background: primaryBg,
                                                foreground: .white,
                                                border: .clear,
                                                fillWidth: true))
                    VStack(alignment: .leading, spacing: 6) {
                        Label("先在空地试加载确认朝向，再正式放。",
                              systemImage: "exclamationmark.triangle.fill")
                            .font(.subheadline.weight(.semibold))
                        Text("生成位置错了会覆盖那里的方块，游戏里没有撤销；结构方块需要创造 / OP 才能拿。")
                            .font(.footnote)
                    }
                    .foregroundStyle(amberText)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(14)
                    .background(amberBg, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                    VStack(spacing: 10) {
                        infoRow("地图画",
                                "\(model.resultArtName) · \(model.resultGridW * model.resultGridH) 张"
                                + "（\(numberingRange(w: model.resultGridW, h: model.resultGridH))）")
                        infoRow("背板", backingLabel(model.resultBacking))
                        if let result = model.result {
                            infoRow("体积增量",
                                    model.resultEstimate >= 0
                                    ? "+\(fmtBytes(result.dbDeltaBytes))（预计 +\(fmtBytes(model.resultEstimate))）"
                                    : "+\(fmtBytes(result.dbDeltaBytes))")
                            infoRow("地图记录",
                                    "新建 \(result.newMapCount) 条 · 复用 \(result.reusedMapCount) 条")
                            if result.inventoryPreset.enabled {
                                infoRow("背包预置",
                                        result.inventoryPreset.summary)
                            }
                        } else {
                            infoRow("体积增量", "—")
                        }
                        infoRow("导入格式",
                                model.importFormat?.importLabel ?? "—")
                        infoRow("输出文件", model.plannedOutputName)
                    }
                    .padding(16)
                    .background(fieldBg, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                    // 导出格式三选一（默认跟随导入格式）+ 写到哪里
                    // （默认另外导出；直接注入仅应用文件区文件、二次确认）。
                    // 自研分段按钮，不用系统 Picker（闪退回退项不加回）。
                    VStack(alignment: .leading, spacing: 12) {
                        segmentedRow(
                            "导出格式", selection: $model.exportFormat,
                            options: SaveFormat.allCases.map {
                                ($0, $0.shortLabel)
                            },
                            caption: "默认跟随导入格式",
                            unselectedBg: innerUnselectedBg)
                        Text("\(model.exportFormat.exportLabel) · "
                             + "\(model.exportFormat.exportDetail)")
                            .font(.caption)
                            .foregroundStyle(secondaryText)
                        writeModeRow(unselectedBg: innerUnselectedBg)
                    }
                    .padding(16)
                    .background(fieldBg, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                    if isInjectMode {
                        Button { confirmExportAction = 1 } label: {
                            Label(model.injected
                                  ? "已直接注入（可再注入）"
                                  : "直接注入到原存档",
                                  systemImage: "arrow.down.doc.fill")
                        }
                        .buttonStyle(ProButtonStyle(background: primaryBg,
                                                    foreground: .white,
                                                    border: .clear,
                                                    fillWidth: true))
                        .disabled(!model.canInject
                                  || model.busyMessage != nil
                                  || model.result == nil)
                    }
                    Button { saveCopy() } label: {
                        Label(model.exportSaved ? "已保存新存档（可再保存）" : "保存新存档",
                              systemImage: "square.and.arrow.down")
                    }
                    .buttonStyle(ProButtonStyle(
                        background: isInjectMode ? toolbarButtonBg : primaryBg,
                        foreground: isInjectMode ? .primary : .white,
                        border: isInjectMode ? borderColor : .clear,
                        fillWidth: true))
                    .disabled(model.result == nil || model.busyMessage != nil)
                    Button { shareOutput() } label: {
                        Label(model.shared ? "已分享新存档（可再分享）" : "分享新存档",
                              systemImage: "square.and.arrow.up")
                    }
                    .buttonStyle(ProButtonStyle(background: toolbarButtonBg,
                                                foreground: .primary,
                                                border: borderColor,
                                                fillWidth: true))
                    .disabled(model.result == nil || model.busyMessage != nil)
                    Button { saveCopyToFilesApp() } label: {
                        Label("保存到文件 App", systemImage: "folder")
                    }
                        .buttonStyle(ProButtonStyle(background: toolbarButtonBg,
                                                    foreground: .primary,
                                                    border: borderColor,
                                                    fillWidth: true))
                        .disabled(model.result == nil || model.busyMessage != nil)
                    if model.canInject && model.backupAvailable {
                        Button { confirmExportAction = 2 } label: {
                            Label("恢复备份（.bak）",
                                  systemImage: "arrow.counterclockwise")
                        }
                        .buttonStyle(ProButtonStyle(
                            background: toolbarButtonBg,
                            foreground: .primary,
                            border: borderColor,
                            fillWidth: true))
                        .disabled(model.busyMessage != nil)
                    }
                    if let message = model.exportMessage {
                        Label(message, systemImage: "checkmark.circle.fill")
                            .font(.footnote.weight(.medium))
                            .foregroundStyle(accent)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(12)
                            .background(accentBg, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    }
                    if let exportError = model.exportError {
                        Label(exportError,
                              systemImage: "exclamationmark.triangle.fill")
                            .font(.footnote.weight(.medium))
                            .foregroundStyle(dangerText)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(12)
                            .background(amberBg, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    }
                    if let busy = model.busyMessage {
                        HStack(spacing: 8) {
                            ProgressView()
                            Text(busy).font(.footnote)
                                .foregroundStyle(secondaryText)
                        }
                    }
                    Button("再导入一张（换图 / 改名后继续）") { sheet = nil }
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(accent)
                        .buttonStyle(.plain)
                        .frame(maxWidth: .infinity, minHeight: 44)
                    Text("用法：结构方块填模板名加载。另外导出默认名带「-地图画」，不会覆盖原存档；直接注入会先备份 .bak、校验后原子替换，失败自动回滚。")
                        .font(.footnote).foregroundStyle(secondaryText)
                }
                .padding(20)
            }
            .background(panelBg)
            .navigationTitle("导入完成")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("关闭") { sheet = nil }
                }
            }
            // 直接注入/恢复备份二次确认（sheet 内单个 alert，
            // 不与根界面 alert 叠加）
            .alert(confirmExportAction == 2
                   ? "恢复备份？" : "直接注入到原存档？",
                   isPresented: Binding(
                       get: { confirmExportAction != nil },
                       set: { if !$0 { confirmExportAction = nil } })) {
                if confirmExportAction == 2 {
                    Button("恢复备份", role: .destructive) {
                        confirmExportAction = nil
                        model.restoreBackup()
                    }
                } else {
                    Button("直接注入", role: .destructive) {
                        confirmExportAction = nil
                        model.injectIntoSource()
                    }
                }
                Button("取消", role: .cancel) {
                    confirmExportAction = nil
                }
            } message: {
                Text(confirmExportAction == 2
                     ? "用 .bak 备份覆盖「\(model.injectTargetName ?? "原存档")」"
                       + "当前内容？备份文件本身会保留。"
                     : "把\(model.exportFormat.exportLabel)新存档写回"
                       + "「\(model.injectTargetName ?? "原存档")」？"
                       + "注入前自动备份原文件为 .bak，校验后原子替换，"
                       + "失败自动回滚。")
            }
        }
        .presentationDetents([.large])
        .presentationDragIndicator(.visible)
        .presentationCornerRadius(24)
    }

    /// 「写到哪里」自研分段行：默认另外导出；直接注入只对应用文件区
    /// 内文件可选，外部文件置灰并说明只能另外导出。
    private func writeModeRow(unselectedBg: Color) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Text("写到哪里")
                    .font(.footnote)
                    .foregroundStyle(secondaryText)
                Text("默认另外导出")
                    .font(.caption)
                    .foregroundStyle(secondaryText)
                Spacer(minLength: 0)
            }
            HStack(spacing: 6) {
                Button {
                    Haptics.selection()
                    model.writeMode = .exportCopy
                } label: {
                    Text("另外导出")
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(1)
                        .frame(maxWidth: .infinity, minHeight: 44)
                }
                .buttonStyle(ProButtonStyle(
                    background: model.writeMode == .exportCopy
                        ? primaryBg : unselectedBg,
                    foreground: model.writeMode == .exportCopy
                        ? .white : .primary,
                    border: borderColor, horizontalPadding: 6))
                Button {
                    Haptics.selection()
                    model.writeMode = .inject
                } label: {
                    Text("直接注入")
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(1)
                        .frame(maxWidth: .infinity, minHeight: 44)
                }
                .buttonStyle(ProButtonStyle(
                    background: model.writeMode == .inject
                        ? primaryBg : unselectedBg,
                    foreground: model.writeMode == .inject
                        ? .white : .primary,
                    border: borderColor, horizontalPadding: 6))
                .disabled(!model.canInject)
                .opacity(model.canInject ? 1 : 0.45)
            }
            .padding(4)
            .background(fieldBg, in: Capsule())
            .overlay(Capsule().stroke(borderColor, lineWidth: 1))
            Text(model.canInject
                 ? "直接注入写回「\(model.injectTargetName ?? "原存档")」，"
                   + "注入前自动备份原文件为 .bak，临时校验后原子替换，"
                   + "失败自动回滚；注入需二次确认。"
                 : "这个存档是从外部打开的，拿不到原文件位置，只能另外导出；"
                   + "从应用文件区打开的存档才能直接注入。")
                .font(.caption)
                .foregroundStyle(secondaryText)
        }
    }

    private func infoRow(_ key: String, _ value: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text(key).foregroundStyle(secondaryText)
            Spacer()
            Text(value).fontWeight(.medium)
                .multilineTextAlignment(.trailing)
        }
        .font(.subheadline)
    }

    // MARK: 动作（全部走原有模型/选择器逻辑）

    /// 「打开存档」进自研文件浏览器（应用文件区）；外部存档走系统选择器。
    private func openSave() {
        guard model.busyMessage == nil else {
            model.errorMessage = "正在处理中，等它完成再打开存档"
            return
        }
        sheet = .browserOpenSave
    }

    private func openSaveFromFilesApp() {
        guard model.busyMessage == nil else {
            model.errorMessage = "正在处理中，等它完成再打开存档"
            return
        }
        if !PickerPresenter.presentSavePicker(onPick: { url in
            model.pickSave(url: url)
        }) { model.errorMessage = "选择器没打开，稍后再试一次" }
    }

    private func chooseImageFromLibrary() {
        guard model.busyMessage == nil else {
            model.errorMessage = "正在处理中，等它完成再选图片"
            return
        }
        sheet = .browserOpenImage
    }

    private func choosePhoto() {
        guard model.busyMessage == nil else {
            model.errorMessage = "正在处理中，等它完成再选图片"
            return
        }
        if !PickerPresenter.presentPhotoPicker(
            onData: { data in model.loadImage(data: data, name: nil) },
            onError: { model.photoLoadFailed() },
            onStarted: { model.photoLoadStarted() }) {
            model.errorMessage = "选择器没打开，稍后再试一次"
        }
    }

    private func chooseImageFile() {
        guard model.busyMessage == nil else {
            model.errorMessage = "正在处理中，等它完成再选图片"
            return
        }
        if !PickerPresenter.presentImageFilePicker(onPick: { url in
            model.loadImageFile(url: url)
        }) { model.errorMessage = "选择器没打开，稍后再试一次" }
    }

    /// 「保存副本」进自研浏览器保存模式（存到应用文件区指定名）；
    /// 导出格式改过先重新打包（prepareOutput），完成页内失败
    /// 显示在 exportError，不弹根 alert。从完成弹窗里点时先关弹窗
    /// 再换 sheet，避免 sheet 叠 sheet。
    private func saveCopy() {
        model.prepareOutput { [self] ok in
            guard ok else {
                if sheet == nil {
                    model.errorMessage = model.exportError
                        ?? "导出文件不在了，重新导入一次再保存"
                }
                return
            }
            if sheet == nil {
                sheet = .browserSave
            } else {
                sheet = nil
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) {
                    sheet = .browserSave
                }
            }
        }
    }

    /// 保存到文件 App（系统导出，保留原有路径；格式改过先重新打包）。
    private func saveCopyToFilesApp() {
        model.prepareOutput { [self] ok in
            guard ok, let out = model.outputURL else {
                if sheet == nil {
                    model.errorMessage = model.exportError
                        ?? "导出文件不在了，重新导入一次再保存"
                }
                return
            }
            presentAfterSheetDismissed {
                if !PickerPresenter.presentExport(url: out, onSaved: {
                    model.exportSaved = true
                }) {
                    model.errorMessage = "保存界面没打开，稍后再试一次"
                }
            }
        }
    }

    private func shareOutput() {
        model.prepareOutput { [self] ok in
            guard ok, let out = model.outputURL else {
                if sheet == nil {
                    model.errorMessage = model.exportError
                        ?? "导出文件不在了，重新导入一次再分享"
                }
                return
            }
            presentAfterSheetDismissed {
                if !PickerPresenter.presentShare(url: out, onShared: {
                    model.shared = true
                }) {
                    model.errorMessage = "分享界面没打开，稍后再试一次"
                }
            }
        }
    }

    /// 从完成弹窗里保存/分享时先关弹窗，等消失动画结束再弹 UIKit 选择器，
    /// 否则根界面已有 presented 的 sheet，选择器会被挡住弹不出来。
    private func presentAfterSheetDismissed(_ action: @escaping () -> Void) {
        if sheet == nil {
            action()
        } else {
            sheet = nil
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) { action() }
        }
    }

    // MARK: 文案小工具

    private func quantLabel(_ bits: Int) -> String {
        switch bits {
        case 8: return "原图 · 8bit"
        case 4: return "省体积 · 4bit"
        default: return "均衡 · 5bit"
        }
    }

    private func adaptLabel(_ mode: AdaptMode) -> String {
        switch mode {
        case .crop: return "裁剪填满"
        case .fit: return "留边"
        case .stretch: return "拉伸"
        }
    }

    private func borderLabel(_ choice: Int) -> String {
        switch choice {
        case 1: return "黑"
        case 2: return "白"
        default: return "平均色"
        }
    }

    private func backingLabel(_ backing: MapArtEngine.Backing) -> String {
        switch backing {
        case .smoothStone: return "平滑石头"
        case .quartz: return "石英块"
        case .none: return "无"
        }
    }

    /// 地图画编号范围（行-列，照安卓）：1×1 只写 1-1。
    private func numberingRange(w: Int, h: Int) -> String {
        (w <= 1 && h <= 1) ? "1-1" : "1-1…\(h)-\(w)"
    }

    /// 从右拆 label：最后 specCount 段是规格，前面拼回文件名
    /// （文件名带「 · 」也不切错）。
    private func splitLabel(_ label: String,
                            specCount: Int) -> (name: String, spec: String) {
        let parts = label.components(separatedBy: " · ")
        guard parts.count > specCount else { return (label, "") }
        return (parts.dropLast(specCount).joined(separator: " · "),
                parts.suffix(specCount).joined(separator: " · "))
    }
}

// MARK: - 应用文件区浏览器（沙盒版，iOS 原生质感）
//
// 功能照旧：标题栏三键、地址栏面包屑、搜索、左侧快速访问、
// 详细信息列表（列头排序）、文件名 + 类型下拉、打开/保存/取消；
// 质感：橙线同语言——奶油纸/暖黑底、实色卡、玻璃承载层、圆形按钮。
// 窄屏（iPhone）只给整屏 detent，窗口化按钮隐藏（medium 会溢出）。
// iOS 沙盒限制：只能浏览应用自己的文件区（Documents 及其子目录 + 临时区），
// 不能浏览整个设备；外部文件经系统选择器导入一次后副本在应用文件区，
// 之后在这里再次打开。单一 sheet 体系内呈现（InfoSheet 的 browser* case），
// 不叠 presentation 修饰符；覆盖/删除确认是 sheet 内部的单个 alert(item:)。

private struct BrowserEntry: Identifiable, Sendable {
    let url: URL
    let name: String
    let isDirectory: Bool
    let size: Int64
    let modified: Date
    let typeLabel: String
    var id: String { url.path }
}

private enum BrowserPendingAlert: Identifiable {
    case overwrite(URL)
    case deleteFile(BrowserEntry)
    var id: String {
        switch self {
        case .overwrite(let url): return "overwrite-\(url.path)"
        case .deleteFile(let entry): return "delete-\(entry.url.path)"
        }
    }
}

private struct FileBrowserView: View {
    enum Mode { case openSave, openImage, saveCopy }
    private enum SortKey { case name, date, type, size }

    let mode: Mode
    @Binding var lastDir: String?
    var saveSource: URL?
    var onOpen: ((URL) -> Void)?
    var onSaved: (() -> Void)?
    var onSaveToFilesApp: (() -> Void)?
    var onShare: (() -> Void)?
    let onClose: () -> Void

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @State private var currentDir: URL
    @State private var entries: [BrowserEntry] = []
    @State private var loading = true
    @State private var loadGeneration = 0
    @State private var selectedPath: String?
    @State private var searchText = ""
    @State private var sortKey: SortKey = .name
    @State private var sortAscending = true
    @State private var typeFilter = 0 // 0 按模式过滤 1 所有文件
    @State private var fileName: String
    @State private var errorText: String?
    @State private var detent: PresentationDetent = .large
    @State private var pendingAlert: BrowserPendingAlert?
    /// 保存/删除后台进行中：界面显示忙碌并禁用按钮，不冻主线程。
    @State private var browserBusy = false
    @FocusState private var nameFocused: Bool

    init(mode: Mode,
         lastDir: Binding<String?>,
         saveSource: URL? = nil,
         onOpen: ((URL) -> Void)? = nil,
         onSaved: (() -> Void)? = nil,
         onSaveToFilesApp: (() -> Void)? = nil,
         onShare: (() -> Void)? = nil,
         onClose: @escaping () -> Void) {
        self.mode = mode
        _lastDir = lastDir
        self.saveSource = saveSource
        self.onOpen = onOpen
        self.onSaved = onSaved
        self.onSaveToFilesApp = onSaveToFilesApp
        self.onShare = onShare
        self.onClose = onClose
        AppFiles.ensureDirectories()
        // 「— 收起」保留的位置优先；失效（目录被删/越界）回模式默认目录。
        let fallback: URL
        switch mode {
        case .openSave: fallback = AppFiles.importedSaves
        case .openImage: fallback = AppFiles.importedImages
        case .saveCopy: fallback = AppFiles.exports
        }
        var initial = fallback
        if let saved = lastDir.wrappedValue {
            let url = URL(fileURLWithPath: saved)
            var isDir: ObjCBool = false
            if FileManager.default.fileExists(atPath: saved, isDirectory: &isDir),
               isDir.boolValue, Self.isWithinRoots(url) {
                initial = url
            }
        }
        _currentDir = State(initialValue: initial)
        _fileName = State(initialValue: saveSource?.lastPathComponent ?? "")
    }

    // MARK: 配色（与主界面同一套，深浅对比度够）

    private var isDark: Bool { colorScheme == .dark }
    private var panelBg: Color {
        isDark ? Color(rgb: 0x292524) : Color.white
    }
    private var sidebarBg: Color {
        isDark ? Color(rgb: 0x1C1917) : Color(rgb: 0xFAF9F5)
    }
    private var fieldBg: Color {
        isDark ? Color(rgb: 0x332E2A) : Color(rgb: 0xF6F1E8)
    }
    private var borderColor: Color { Color(.separator) }
    private var secondaryText: Color { .secondary }
    private var accent: Color {
        isDark ? Color(rgb: 0xE8A87C) : Color(rgb: 0xB9552F)
    }
    private var primaryBg: Color { Color(rgb: 0xB9552F) }
    private var toolbarButtonBg: Color {
        isDark ? Color(rgb: 0x332E2A) : Color.white
    }
    private var dangerText: Color { isDark ? Color(rgb: 0xFF6961) : Color(rgb: 0xC81E1E) }
    // 选中态用陶土橙
    private var selectedBg: Color { accent.opacity(isDark ? 0.26 : 0.15) }

    private var title: String {
        switch mode {
        case .openSave: return "打开存档"
        case .openImage: return "选择图片"
        case .saveCopy: return "保存副本"
        }
    }

    private var typeFilterLabel: String {
        if typeFilter == 1 { return "所有文件 (*.*)" }
        switch mode {
        case .openSave, .saveCopy: return "存档文件 (*.zip;*.mcworld)"
        case .openImage: return "图片文件"
        }
    }

    // MARK: 主体

    var body: some View {
        GeometryReader { geo in
            // 680pt 以下侧栏收成 chips：iPad 分屏 / 竖屏 sheet 里列表不被挤
            let narrow = geo.size.width < 680
            VStack(spacing: 0) {
                titleBar(narrow: narrow)
                addressRow(narrow: narrow)
                Divider().overlay(borderColor)
                HStack(spacing: 0) {
                    if !narrow {
                        sidebar(width: min(216, max(180, geo.size.width * 0.27)))
                        Divider().overlay(borderColor)
                    }
                    VStack(spacing: 0) {
                        if narrow { rootChips }
                        columnHeader(narrow: narrow)
                        fileList(narrow: narrow)
                    }
                }
                .frame(maxHeight: .infinity)
                Divider().overlay(borderColor)
                footer(narrow: narrow)
            }
            .background(panelBg)
            .overlay {
                if browserBusy {
                    ZStack {
                        Color.black.opacity(0.25)
                        ProgressView("处理中…")
                            .padding(20)
                            .background(panelBg,
                                        in: RoundedRectangle(cornerRadius: 16,
                                                             style: .continuous))
                    }
                }
            }
        }
        // 窄屏（compact，如 iPhone）只给整屏：medium 高度内容溢出；
        // 宽屏（iPad）保留半屏/整屏两档。
        .presentationDetents(horizontalSizeClass == .compact
                             ? [.large] : [.medium, .large],
                             selection: $detent)
        .presentationDragIndicator(.visible)
        .presentationCornerRadius(24)
        .background(sidebarBg.ignoresSafeArea())
        .onChange(of: horizontalSizeClass) { _, newValue in
            if newValue == .compact { detent = .large }
        }
        .animation(.easeInOut(duration: 0.2), value: loading)
        .alert(item: $pendingAlert) { alert in
            switch alert {
            case .overwrite(let dest):
                Alert(title: Text("覆盖已有文件？"),
                      message: Text("「\(dest.lastPathComponent)」已经存在，保存会覆盖它。"),
                      primaryButton: .destructive(Text("覆盖")) { performSave(to: dest) },
                      secondaryButton: .cancel(Text("取消")))
            case .deleteFile(let entry):
                Alert(title: Text("删除这个文件？"),
                      message: Text("「\(entry.name)」会从应用文件区删除，不能恢复。"),
                      primaryButton: .destructive(Text("删除")) { performDelete(entry) },
                      secondaryButton: .cancel(Text("取消")))
            }
        }
        .onAppear {
            lastDir = currentDir.path
            load()
        }
        .onChange(of: currentDir) { _, newDir in
            lastDir = newDir.path
            selectedPath = nil
            searchText = ""
            errorText = nil
            if mode != .saveCopy { fileName = "" }
            load()
        }
    }

    // MARK: 标题栏三键（都是真功能）

    private func titleBar(narrow: Bool) -> some View {
        HStack(spacing: 10) {
            Image(systemName: mode == .openImage ? "photo" : "archivebox")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(accent)
                .accessibilityHidden(true)
            Text(title)
                .font(.headline)
                .lineLimit(1)
            Spacer(minLength: 4)
            browserWindowButton(symbol: "minus", label: "收起（保留当前位置，下次打开回到这里）") {
                onClose()
            }
            // 窄屏只有整屏一档，窗口化按钮隐藏（点了也没处去）
            if !narrow && horizontalSizeClass != .compact {
                browserWindowButton(symbol: detent == .large
                                        ? "arrow.down.right.and.arrow.up.left" : "square",
                                    label: detent == .large ? "窗口化（半屏）" : "全屏（整屏）") {
                    withAnimation(.spring(response: 0.38, dampingFraction: 0.88)) {
                        detent = detent == .large ? .medium : .large
                    }
                }
            }
            browserWindowButton(symbol: "xmark",
                                label: "关闭（下次打开回到默认文件夹）", danger: true) {
                lastDir = nil
                onClose()
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 6)
        .frame(minHeight: 50)
        .barSurface(border: borderColor, edge: .bottom)
    }

    private func browserWindowButton(symbol: String, label: String,
                                     danger: Bool = false,
                                     action: @escaping () -> Void) -> some View {
        Button {
            Haptics.tap()
            action()
        } label: {
            Image(systemName: symbol)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(danger ? dangerText : Color.primary)
                .frame(width: 36, height: 36)
                .background(fieldBg, in: Circle())
                .overlay(Circle().stroke(borderColor, lineWidth: 1))
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }

    // MARK: 地址栏面包屑 + 搜索

    private func addressRow(narrow: Bool) -> some View {
        Group {
            if narrow {
                VStack(spacing: 8) {
                    breadcrumbBar
                    searchField
                }
            } else {
                HStack(spacing: 10) {
                    breadcrumbBar
                    searchField.frame(width: 250)
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
    }

    private var breadcrumbBar: some View {
        HStack(spacing: 4) {
            Button {
                if let parent = parentWithinRoots(of: currentDir) {
                    currentDir = parent
                }
            } label: {
                Image(systemName: "arrow.up")
                    .font(.footnote.weight(.semibold))
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(parentWithinRoots(of: currentDir) == nil)
            .opacity(parentWithinRoots(of: currentDir) == nil ? 0.35 : 1)
            .accessibilityLabel("上一级文件夹")
            ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 2) {
                    ForEach(Array(breadcrumb.enumerated()), id: \.offset) { index, crumb in
                        if index > 0 {
                            Image(systemName: "chevron.right")
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundStyle(secondaryText)
                        }
                        Button {
                            currentDir = crumb.url
                        } label: {
                            Text(crumb.name)
                                .font(.footnote.weight(
                                    index == breadcrumb.count - 1
                                        ? .semibold : .regular))
                                .lineLimit(1)
                                .padding(.horizontal, 6)
                                .frame(minHeight: 44)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .id(index)
                    }
                }
            }
            // 目录变深时滚到末项，当前文件夹名始终可见
            .onAppear { proxy.scrollTo(breadcrumb.count - 1, anchor: .trailing) }
            .onChange(of: currentDir) { _, _ in
                proxy.scrollTo(breadcrumb.count - 1, anchor: .trailing)
            }
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 6)
        .frame(minHeight: 44)
        .background(fieldBg, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(borderColor, lineWidth: 1))
    }

    private var searchField: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass")
                .font(.footnote)
                .foregroundStyle(secondaryText)
            TextField("搜索", text: $searchText)
                .onChange(of: searchText) { _, value in
                    if value.count > 256 { searchText = String(value.prefix(256)) }
                }
                .textFieldStyle(.plain)
                .font(.callout)
                .autocorrectionDisabled()
                .submitLabel(.search)
            if !searchText.isEmpty {
                Button {
                    searchText = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(secondaryText)
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("清除搜索")
            }
        }
        .padding(.horizontal, 12)
        .frame(minHeight: 44)
        .background(fieldBg, in: Capsule())
        .overlay(Capsule().stroke(borderColor, lineWidth: 1))
    }

    /// 面包屑：命中的根目录名 + 相对子路径，逐级可点。
    private var breadcrumb: [(name: String, url: URL)] {
        guard let root = matchingRoot(of: currentDir) else {
            return [(currentDir.lastPathComponent, currentDir)]
        }
        var crumbs: [(String, URL)] = [(root.name, root.url)]
        let relative = String(currentDir.path.dropFirst(root.url.path.count))
            .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        if !relative.isEmpty {
            var url = root.url
            for component in relative.split(separator: "/") {
                url = url.appendingPathComponent(String(component), isDirectory: true)
                crumbs.append((String(component), url))
            }
        }
        return crumbs
    }

    // MARK: 左侧导航 / 窄屏根目录 chips

    private func rootIcon(_ name: String) -> String {
        switch name {
        case "应用文件区": return "internaldrive"
        case "导入的存档": return "archivebox"
        case "导入的图片": return "photo.on.rectangle"
        case "导出": return "square.and.arrow.up"
        default: return "clock"
        }
    }

    private func sidebar(width: CGFloat) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 2) {
                Text("快速访问")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(secondaryText)
                    .padding(.horizontal, 10)
                    .padding(.bottom, 4)
                ForEach(AppFiles.roots, id: \.name) { root in
                    let active = matchingRoot(of: currentDir)?.name == root.name
                    Button {
                        currentDir = root.url
                    } label: {
                        HStack(spacing: 8) {
                            Image(systemName: rootIcon(root.name))
                                .font(.footnote)
                                .foregroundStyle(active ? accent : secondaryText)
                                .frame(width: 18)
                            Text(root.name)
                                .font(.footnote.weight(active ? .semibold : .regular))
                                .foregroundStyle(Color.primary)
                                .lineLimit(1)
                            Spacer(minLength: 0)
                        }
                        .padding(.horizontal, 10)
                        .frame(minHeight: 44)
                        .background(active ? selectedBg : Color.clear,
                                    in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(active ? .isSelected : [])
                }
                Text("沙盒限制：只能浏览应用自己的文件区。外部存档/图片先经系统选择器导入一次，副本会存到这里。")
                    .font(.caption)
                    .foregroundStyle(secondaryText)
                    .padding(.horizontal, 10)
                    .padding(.top, 10)
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(width: width)
        .background(sidebarBg)
    }

    private var rootChips: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(AppFiles.roots, id: \.name) { root in
                    let active = matchingRoot(of: currentDir)?.name == root.name
                    Button {
                        Haptics.selection()
                        currentDir = root.url
                    } label: {
                        Text(root.name)
                            .font(.footnote.weight(active ? .semibold : .regular))
                            .foregroundStyle(active ? Color.white : Color.primary)
                            .lineLimit(1)
                            .padding(.horizontal, 14)
                            .frame(minHeight: 44)
                            .background(active ? primaryBg : fieldBg, in: Capsule())
                            .overlay(Capsule().stroke(borderColor, lineWidth: 1))
                            .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(active ? .isSelected : [])
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
        }
        .background(sidebarBg)
    }

    // MARK: 详细信息列表（列头排序）

    private var visibleEntries: [BrowserEntry] {
        let filtered = entries.filter { entry in
            if entry.isDirectory {
                // 文件夹始终显示（要能进去），搜索时按名字过滤。
                return searchText.isEmpty
                    || entry.name.localizedCaseInsensitiveContains(searchText)
            }
            if typeFilter == 0 && !matchesMode(entry) { return false }
            return searchText.isEmpty
                || entry.name.localizedCaseInsensitiveContains(searchText)
        }
        return filtered.sorted { a, b in
            if a.isDirectory != b.isDirectory { return a.isDirectory }
            // 严格弱序：相等时返回 false 方向由三路比较决定，不能用 !less
            // （相等时 !less 为 true 会破坏排序契约）；同键再按名/路径定序。
            let primary: ComparisonResult
            switch sortKey {
            case .name:
                primary = a.name.localizedStandardCompare(b.name)
            case .date:
                primary = a.modified == b.modified ? .orderedSame
                    : (a.modified < b.modified ? .orderedAscending : .orderedDescending)
            case .type:
                primary = a.typeLabel.localizedStandardCompare(b.typeLabel)
            case .size:
                primary = a.size == b.size ? .orderedSame
                    : (a.size < b.size ? .orderedAscending : .orderedDescending)
            }
            var result = primary
            if result == .orderedSame {
                result = a.name.localizedStandardCompare(b.name)
            }
            if result == .orderedSame {
                result = a.url.path.localizedStandardCompare(b.url.path)
            }
            return sortAscending ? result == .orderedAscending
                                 : result == .orderedDescending
        }
    }

    private func matchesMode(_ entry: BrowserEntry) -> Bool {
        let ext = entry.url.pathExtension.lowercased()
        switch mode {
        case .openSave, .saveCopy: return ext == "zip" || ext == "mcworld"
        case .openImage:
            return ["png", "jpg", "jpeg", "heic", "heif", "gif", "webp", "bmp", "tiff", "img"]
                .contains(ext)
        }
    }

    private func columnHeader(narrow: Bool) -> some View {
        HStack(spacing: 8) {
            Color.clear.frame(width: 20, height: 1)
            sortHeader("名称", key: .name)
                .frame(maxWidth: .infinity, alignment: .leading)
            if !narrow {
                sortHeader("修改日期", key: .date).frame(width: 96, alignment: .leading)
                sortHeader("类型", key: .type).frame(width: 112, alignment: .leading)
            }
            sortHeader("大小", key: .size, alignment: .trailing).frame(width: 72, alignment: .trailing)
            Color.clear.frame(width: 12, height: 1)
        }
        .padding(.horizontal, 16)
        .frame(minHeight: 44)
        .background(sidebarBg)
        .overlay(alignment: .bottom) { Divider().overlay(borderColor) }
    }

    private func sortHeader(_ title: String, key: SortKey,
                            alignment: Alignment = .leading) -> some View {
        Button {
            if sortKey == key {
                sortAscending.toggle()
            } else {
                sortKey = key
                sortAscending = true
            }
        } label: {
            HStack(spacing: 3) {
                if alignment == .trailing { Spacer(minLength: 0) }
                Text(title)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(secondaryText)
                if sortKey == key {
                    Image(systemName: sortAscending ? "chevron.up" : "chevron.down")
                        .font(.caption2.weight(.bold))
                        .foregroundStyle(accent)
                }
                if alignment != .trailing { Spacer(minLength: 0) }
            }
            // 命中区满列宽、高 44，不只文字那一小块
            .frame(maxWidth: .infinity, minHeight: 44, alignment: alignment)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("按\(title)排序")
    }

    @ViewBuilder
    private func fileList(narrow: Bool) -> some View {
        if loading {
            VStack(spacing: 12) {
                ProgressView()
                Text("正在读取文件夹…").foregroundStyle(secondaryText)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if visibleEntries.isEmpty {
            ScrollView {
                VStack(spacing: 10) {
                    Image(systemName: "folder")
                        .font(.system(size: 36))
                        .foregroundStyle(secondaryText)
                    Text(searchText.isEmpty ? "这个文件夹是空的" : "没有符合条件的文件")
                        .foregroundStyle(secondaryText)
                    if searchText.isEmpty && mode == .openSave {
                        Text("外部存档先用「文件 → 从文件 App 打开存档」导入一次，副本会出现在这里。")
                            .font(.footnote)
                            .foregroundStyle(secondaryText)
                            .multilineTextAlignment(.center)
                    }
                    if searchText.isEmpty && mode == .openImage {
                        Text("外部图片先从相册或文件选择一次，副本会出现在这里。")
                            .font(.footnote)
                            .foregroundStyle(secondaryText)
                            .multilineTextAlignment(.center)
                    }
                }
                .padding(24)
                .frame(maxWidth: .infinity)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ScrollView {
                LazyVStack(spacing: 1) {
                    ForEach(visibleEntries) { entry in
                        fileRow(entry, narrow: narrow)
                    }
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 6)
            }
            .scrollDismissesKeyboard(.interactively)
        }
    }

    private func fileRow(_ entry: BrowserEntry, narrow: Bool) -> some View {
        let selected = selectedPath == entry.url.path
        return Button {
            if entry.isDirectory {
                currentDir = entry.url
            } else {
                Haptics.selection()
                selectedPath = entry.url.path
                fileName = entry.name
                errorText = nil
            }
        } label: {
            HStack(spacing: 8) {
                Image(systemName: entryIcon(entry))
                    .font(.callout)
                    .foregroundStyle(entry.isDirectory ? accent : secondaryText)
                    .frame(width: 20)
                Text(entry.name)
                    .font(.footnote.weight(selected ? .semibold : .regular))
                    .foregroundStyle(Color.primary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if !narrow {
                    Text(Self.dateText(entry.modified))
                        .font(.footnote)
                        .foregroundStyle(secondaryText)
                        .frame(width: 96, alignment: .leading)
                    Text(entry.typeLabel)
                        .font(.footnote)
                        .foregroundStyle(secondaryText)
                        .lineLimit(1)
                        .frame(width: 112, alignment: .leading)
                }
                Text(entry.isDirectory ? "—" : fmtBytes(entry.size))
                    .font(.footnote)
                    .foregroundStyle(secondaryText)
                    .frame(width: 72, alignment: .trailing)
                Image(systemName: "chevron.right")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(secondaryText)
                    .opacity(entry.isDirectory ? 1 : 0)
                    .frame(width: 12)
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, 8)
            .frame(minHeight: 44)
            .background(selected ? selectedBg : Color.clear,
                        in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .contextMenu {
            if entry.isDirectory {
                Button("打开文件夹") { currentDir = entry.url }
            } else if mode != .saveCopy {
                Button("打开") {
                    selectedPath = entry.url.path
                    fileName = entry.name
                    confirmPrimary()
                }
            }
            if canDelete(entry) {
                Button("删除", role: .destructive) {
                    pendingAlert = .deleteFile(entry)
                }
            }
        }
    }

    private func entryIcon(_ entry: BrowserEntry) -> String {
        if entry.isDirectory { return "folder.fill" }
        let ext = entry.url.pathExtension.lowercased()
        if ext == "zip" || ext == "mcworld" { return "archivebox" }
        if ["png", "jpg", "jpeg", "heic", "heif", "gif", "webp", "bmp", "tiff", "img"].contains(ext) {
            return "photo"
        }
        return "doc"
    }

    /// 只能删应用文件区（Documents）里的普通文件/文件夹：
    /// 根目录本身、临时区、当前导出源文件都不给删。
    private func canDelete(_ entry: BrowserEntry) -> Bool {
        let docs = AppFiles.documents.path
        guard entry.url.path.hasPrefix(docs + "/") else { return false }
        if AppFiles.roots.contains(where: { $0.url.path == entry.url.path }) { return false }
        if let saveSource, saveSource.path == entry.url.path { return false }
        return true
    }

    // MARK: 底部：文件名 + 类型 + 打开/保存/取消

    private func footer(narrow: Bool) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            if let errorText {
                Label(errorText, systemImage: "exclamationmark.circle.fill")
                    .font(.footnote.weight(.medium))
                    .foregroundStyle(dangerText)
            }
            // 窄屏：文件名一行、类型一行、操作按钮一行，互不挤压
            if narrow {
                fileNameRow
                HStack(spacing: 10) {
                    typeFilterMenu
                    Spacer(minLength: 0)
                }
                if mode == .saveCopy {
                    HStack(spacing: 8) {
                        saveExtraButtons
                        Spacer(minLength: 0)
                    }
                }
                HStack(spacing: 10) {
                    Spacer(minLength: 0)
                    primaryButtons(narrow: true)
                }
            } else {
                HStack(spacing: 10) {
                    fileNameRow
                    typeFilterMenu
                }
                HStack(spacing: 10) {
                    if mode == .saveCopy {
                        saveExtraButtons
                    }
                    Spacer()
                    primaryButtons(narrow: false)
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .barSurface(border: borderColor, edge: .top)
    }

    private var fileNameRow: some View {
        HStack(spacing: 10) {
            Text("文件名:")
                .font(.footnote)
                .foregroundStyle(secondaryText)
                .fixedSize()
            TextField(mode == .saveCopy ? "新存档名.zip" : "选择或输入文件名",
                      text: $fileName)
                .onChange(of: fileName) { _, value in
                    if value.count > 256 { fileName = String(value.prefix(256)) }
                }
                .textFieldStyle(.plain)
                .font(.callout)
                .autocorrectionDisabled()
                .focused($nameFocused)
                .submitLabel(mode == .saveCopy ? .done : .go)
                .onSubmit { confirmPrimary() }
                .padding(.horizontal, 12)
                .frame(minHeight: 44)
                .background(fieldBg, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .stroke(nameFocused ? accent : borderColor,
                            lineWidth: nameFocused ? 1.5 : 1))
        }
    }

    private var typeFilterMenu: some View {
        Menu {
            Button {
                typeFilter = 0
            } label: {
                if typeFilter == 0 {
                    Label(defaultTypeLabel, systemImage: "checkmark")
                } else {
                    Text(defaultTypeLabel)
                }
            }
            Button {
                typeFilter = 1
            } label: {
                if typeFilter == 1 {
                    Label("所有文件 (*.*)", systemImage: "checkmark")
                } else {
                    Text("所有文件 (*.*)")
                }
            }
        } label: {
            HStack(spacing: 6) {
                Text(typeFilterLabel)
                    .font(.footnote)
                    .foregroundStyle(Color.primary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
                Image(systemName: "chevron.up.chevron.down")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(secondaryText)
            }
            .padding(.horizontal, 12)
            .frame(minHeight: 44)
            .background(fieldBg, in: Capsule())
            .overlay(Capsule().stroke(borderColor, lineWidth: 1))
            .contentShape(Capsule())
        }
    }

    @ViewBuilder
    private var saveExtraButtons: some View {
        Button { onSaveToFilesApp?() } label: {
            Label("保存到文件 App", systemImage: "folder")
        }
        .buttonStyle(ProButtonStyle(background: toolbarButtonBg,
                                    foreground: .primary,
                                    border: borderColor))
        .disabled(browserBusy || !(saveSource.map {
            FileManager.default.fileExists(atPath: $0.path)
        } ?? false))
        Button { onShare?() } label: {
            Label("分享", systemImage: "square.and.arrow.up")
        }
        .buttonStyle(ProButtonStyle(background: toolbarButtonBg,
                                    foreground: .primary,
                                    border: borderColor))
        .disabled(browserBusy || !(saveSource.map {
            FileManager.default.fileExists(atPath: $0.path)
        } ?? false))
    }

    @ViewBuilder
    private func primaryButtons(narrow: Bool) -> some View {
        Button(mode == .saveCopy ? "保存" : "打开") { confirmPrimary() }
            .buttonStyle(ProButtonStyle(background: primaryBg,
                                        foreground: .white,
                                        border: .clear,
                                        horizontalPadding: narrow ? 22 : 28))
            .disabled(!primaryEnabled)
        Button("取消") { onClose() }
            .buttonStyle(ProButtonStyle(background: toolbarButtonBg,
                                        foreground: .primary,
                                        border: borderColor,
                                        horizontalPadding: narrow ? 20 : 24))
            .disabled(browserBusy)
    }

    private var defaultTypeLabel: String {
        switch mode {
        case .openSave, .saveCopy: return "存档文件 (*.zip;*.mcworld)"
        case .openImage: return "图片文件"
        }
    }

    private var primaryEnabled: Bool {
        switch mode {
        case .saveCopy:
            return !browserBusy
                && (saveSource.map {
                    FileManager.default.fileExists(atPath: $0.path)
                } ?? false)
                && !fileName.trimmingCharacters(in: .whitespaces).isEmpty
        case .openSave, .openImage:
            return selectedPath != nil
                || !fileName.trimmingCharacters(in: .whitespaces).isEmpty
        }
    }

    // MARK: 打开 / 保存动作

    private func confirmPrimary() {
        errorText = nil
        switch mode {
        case .openSave, .openImage:
            let typed = fileName.trimmingCharacters(in: .whitespaces)
            let target: URL?
            if !typed.isEmpty {
                let candidate = currentDir.appendingPathComponent(typed)
                var isDir: ObjCBool = false
                if FileManager.default.fileExists(atPath: candidate.path,
                                                  isDirectory: &isDir),
                   !isDir.boolValue {
                    target = candidate
                } else if let selectedPath,
                          URL(fileURLWithPath: selectedPath).lastPathComponent == typed {
                    target = URL(fileURLWithPath: selectedPath)
                } else {
                    errorText = "当前文件夹里找不到「\(typed)」，从列表里选一个文件。"
                    return
                }
            } else if let selectedPath {
                target = URL(fileURLWithPath: selectedPath)
            } else {
                errorText = "先从列表里选一个文件。"
                return
            }
            guard let target else { return }
            guard Self.isWithinRoots(target.standardizedFileURL) else {
                errorText = "只能打开应用文件区里的文件。"
                return
            }
            let probe = BrowserEntry(url: target, name: target.lastPathComponent,
                                     isDirectory: false, size: 0,
                                     modified: .distantPast, typeLabel: "")
            if !matchesMode(probe) {
                errorText = mode == .openSave
                    ? "请选择存档文件（.zip / .mcworld）。"
                    : "请选择图片文件。"
                return
            }
            onOpen?(target)
        case .saveCopy:
            guard let saveSource else {
                errorText = "导出文件不在了，重新导入一次再保存。"
                return
            }
            let typed = fileName.trimmingCharacters(in: .whitespaces)
            if typed.isEmpty {
                errorText = "文件名不能为空。"
                return
            }
            if typed.hasPrefix(".") {
                errorText = "文件名不能以 . 开头（隐藏文件），换个名字。"
                return
            }
            if typed.contains(where: { "/\\:*?\"<>|".contains($0) })
                || typed.unicodeScalars.contains(where: {
                    $0.value < 0x20 || $0.value == 0x7F
                        || (0x80...0x9F).contains($0.value)
                }) {
                errorText = "文件名不能带 / \\ : * ? \" < > | 和控制字符。"
                return
            }
            // 后缀与安卓统一：无扩展名补 .zip、以 . 结尾补 zip、
            // 已有扩展名原样保留（不乱改名）。
            let name: String
            if !typed.contains(".") {
                name = typed + ".zip"
            } else if typed.hasSuffix(".") {
                name = typed + "zip"
            } else {
                name = typed
            }
            if name.utf8.count > 240 {
                errorText = "文件名太长了，缩短一点再保存。"
                return
            }
            if !FileManager.default.fileExists(atPath: saveSource.path) {
                errorText = "导出文件不在了，重新导入一次再保存。"
                return
            }
            let dest = currentDir.appendingPathComponent(name)
            if dest.path == saveSource.path {
                errorText = "这就是导出文件本身，换个名字或文件夹保存。"
                return
            }
            var destIsDir: ObjCBool = false
            if FileManager.default.fileExists(atPath: dest.path,
                                              isDirectory: &destIsDir),
               destIsDir.boolValue {
                errorText = "已经有同名文件夹了，换个名字。"
                return
            }
            if FileManager.default.fileExists(atPath: dest.path) {
                pendingAlert = .overwrite(dest)
            } else {
                performSave(to: dest)
            }
        }
    }

    private func performSave(to dest: URL) {
        guard let saveSource, !browserBusy else { return }
        browserBusy = true
        errorText = nil
        Task {
            // 复制大文件走后台，不冻主线程；忙碌遮罩+禁用按钮防重复点
            let ok = await Task.detached(priority: .userInitiated) { () -> Bool in
                let fm = FileManager.default
                do {
                    if fm.fileExists(atPath: dest.path) {
                        // 覆盖也走临时文件替换，失败不把原文件弄没。
                        let temp = dest.deletingLastPathComponent()
                            .appendingPathComponent(".保存中-\(UUID().uuidString).tmp")
                        try fm.copyItem(at: saveSource, to: temp)
                        do {
                            _ = try fm.replaceItemAt(dest, withItemAt: temp)
                        } catch {
                            try? fm.removeItem(at: temp)
                            throw error
                        }
                    } else {
                        try fm.copyItem(at: saveSource, to: dest)
                    }
                    return true
                } catch {
                    return false
                }
            }.value
            browserBusy = false
            if ok {
                Haptics.success()
                onSaved?()
                onClose()
            } else {
                errorText = "保存失败：这个位置可能没有写入权限，换个文件夹试试。"
            }
        }
    }

    private func performDelete(_ entry: BrowserEntry) {
        guard !browserBusy else { return }
        browserBusy = true
        Task {
            let ok = await Task.detached(priority: .userInitiated) { () -> Bool in
                (try? FileManager.default.removeItem(at: entry.url)) != nil
            }.value
            browserBusy = false
            if ok {
                if selectedPath == entry.url.path { selectedPath = nil }
                load()
            } else {
                errorText = "删除失败：「\(entry.name)」没删掉。"
            }
        }
    }

    // MARK: 目录读取与路径边界

    private func load() {
        loadGeneration += 1
        let generation = loadGeneration
        let dir = currentDir
        loading = true
        Task {
            let scanned = await Task.detached(priority: .userInitiated) {
                Self.scan(dir)
            }.value
            guard generation == loadGeneration else { return }
            entries = scanned
            loading = false
            if let selectedPath,
               !scanned.contains(where: { $0.url.path == selectedPath }) {
                self.selectedPath = nil
            }
        }
    }

    private nonisolated static func scan(_ dir: URL) -> [BrowserEntry] {
        let keys: [URLResourceKey] = [.isDirectoryKey, .fileSizeKey,
                                      .contentModificationDateKey]
        guard let urls = try? FileManager.default.contentsOfDirectory(
            at: dir, includingPropertiesForKeys: keys,
            options: [.skipsHiddenFiles]) else { return [] }
        return urls.map { url in
            let values = try? url.resourceValues(forKeys: Set(keys))
            let isDir = values?.isDirectory ?? false
            return BrowserEntry(
                url: url,
                name: url.lastPathComponent,
                isDirectory: isDir,
                size: Int64(values?.fileSize ?? 0),
                modified: values?.contentModificationDate ?? .distantPast,
                typeLabel: typeLabel(url: url, isDirectory: isDir))
        }
    }

    private nonisolated static func typeLabel(url: URL, isDirectory: Bool) -> String {
        if isDirectory { return "文件夹" }
        let ext = url.pathExtension.lowercased()
        switch ext {
        case "zip": return "ZIP 压缩文件"
        case "mcworld": return "MCWORLD 文件"
        case "png", "jpg", "jpeg", "heic", "heif", "gif", "webp", "bmp", "tiff":
            return "\(ext.uppercased()) 图片"
        case "": return "文件"
        default: return "\(ext.uppercased()) 文件"
        }
    }

    private static func dateText(_ date: Date) -> String {
        if date == .distantPast { return "—" }
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter.string(from: date)
    }

    private static func isWithinRoots(_ url: URL) -> Bool {
        AppFiles.roots.contains { root in
            url.path == root.url.path || url.path.hasPrefix(root.url.path + "/")
        }
    }

    /// 命中的最深根目录（导入的存档在 Documents 内，要认它而不是应用文件区）。
    private func matchingRoot(of url: URL) -> (name: String, url: URL)? {
        AppFiles.roots
            .filter { url.path == $0.url.path || url.path.hasPrefix($0.url.path + "/") }
            .max { $0.url.path.count < $1.url.path.count }
    }

    private func parentWithinRoots(of url: URL) -> URL? {
        guard let root = matchingRoot(of: url), url.path != root.url.path else {
            return nil
        }
        return url.deletingLastPathComponent()
    }
}
