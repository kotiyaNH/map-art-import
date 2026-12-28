import CryptoKit
import Foundation
import UIKit

// MARK: - 通用小工具

/// 文件大小人话格式：B / KB / MB 一位小数（存档行、预计、实际增量、
/// 文件浏览器共用同一口径）。
func fmtBytes(_ bytes: Int64) -> String {
    let sign = bytes < 0 ? "-" : ""
    let value = bytes.magnitude
    if value < 1024 { return "\(sign)\(value) B" }
    if value < 1024 * 1024 {
        return sign + String(format: "%.1f KB", Double(value) / 1024)
    }
    if value < 1024 * 1024 * 1024 {
        return sign + String(format: "%.1f MB",
                             Double(value) / 1024 / 1024)
    }
    return sign + String(format: "%.2f GB",
                         Double(value) / 1024 / 1024 / 1024)
}

/// 增量显示：正数带 +，负数只带 -（不出现 +-）。
func fmtSignedBytes(_ bytes: Int64) -> String {
    bytes >= 0 ? "+\(fmtBytes(bytes))" : fmtBytes(bytes)
}

/// 触感反馈三档：轻点 / 选择 / 成功 / 出错，只在关键动作上用。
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

// MARK: - 应用文件区
//
// 自研文件浏览器只看应用自己的 Documents
// （文件 App 里也能看到，UIFileSharingEnabled 已开）。
// 外部存档/图片走系统选择器一次导入，导入后副本归档进 Documents 的
// 「导入的存档 / 导入的图片」，之后能在自研浏览器里再次打开；
// 导出落在 Documents/导出，浏览器里可见、可再保存。
//
// 本文件全部函数都是同步文件 IO：只能在后台调用，启动路径禁止直调
// （MapArtStore 初始化零文件操作，启动维护走 performStartupMaintenance
// 的后台任务）。

enum AppFiles {
    static var documents: URL {
        FileManager.default.urls(for: .documentDirectory,
                                 in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
    }

    static var importedSaves: URL {
        documents.appendingPathComponent("导入的存档", isDirectory: true)
    }

    static var importedImages: URL {
        documents.appendingPathComponent("导入的图片", isDirectory: true)
    }

    static var exports: URL {
        documents.appendingPathComponent("导出", isDirectory: true)
    }

    static var temporary: URL { FileManager.default.temporaryDirectory }

    /// 解压工作副本根目录（Application Support/MapArtImport/work），
    /// 每次选存档在其下建一个新 UUID 子目录。
    static var workBase: URL {
        let base = FileManager.default.urls(
            for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? temporary
        return base.appendingPathComponent("MapArtImport/work",
                                           isDirectory: true)
    }

    /// 文件浏览器快速访问根目录（名称 + 路径），顺序即界面顺序。
    static var roots: [(name: String, url: URL)] {
        [("应用文件区", documents),
         ("导入的存档", importedSaves),
         ("导入的图片", importedImages),
         ("导出", exports)]
    }

    static func ensureDirectories() {
        for dir in [importedSaves, importedImages, exports] {
            try? FileManager.default.createDirectory(
                at: dir, withIntermediateDirectories: true)
        }
    }

    /// 新建一个工作副本目录路径（不预建，解压时由 ZipArchive 建）。
    static func freshWorkDirectory() -> URL {
        workBase.appendingPathComponent(UUID().uuidString, isDirectory: true)
    }

    /// 启动维护（后台调用）：建目录、迁移旧版导出、清上次运行残留的
    /// 解压副本。只删修改时间早于本次启动时刻的副本目录——本次运行
    /// 新建的副本修改时间必然晚于启动时刻，不会被误删，哪怕用户
    /// 一打开就选存档、清理任务还没跑完。
    static func performStartupMaintenance(launchedAt: Date) {
        ensureDirectories()
        migrateLegacyExports()
        let fm = FileManager.default
        guard let stale = try? fm.contentsOfDirectory(
            at: workBase,
            includingPropertiesForKeys: [.contentModificationDateKey])
        else { return }
        for url in stale {
            let modified = (try? url.resourceValues(
                forKeys: [.contentModificationDateKey]))?
                .contentModificationDate
            // 读不到修改时间就不删，宁可留残留也不误删在用副本。
            guard let modified, modified < launchedAt else { continue }
            try? fm.removeItem(at: url)
        }
    }

    // MARK: 归档去重

    /// 文件大小（读不到返回 nil）。
    static func fileSize(of url: URL) -> Int? {
        (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize
    }

    /// 文件内容哈希（流式 SHA-256，不整文件进内存）；读不出返回 nil，
    /// 不能拿半截内容的哈希去比对误判同一文件。
    private static func fileHash(_ url: URL) -> String? {
        guard let handle = try? FileHandle(forReadingFrom: url) else {
            return nil
        }
        defer { try? handle.close() }
        var hasher = SHA256()
        while true {
            let chunk: Data?
            do {
                chunk = try handle.read(upToCount: 256 * 1024)
            } catch {
                return nil
            }
            guard let chunk, !chunk.isEmpty else { break }
            hasher.update(data: chunk)
        }
        return hasher.finalize()
            .map { String(format: "%02x", $0) }.joined()
    }

    /// 把外部导入的副本归档进应用文件区：同名同大小且内容哈希相同才
    /// 视为同一文件不重复存（只比大小会把同名同大小的不同存档误判
    /// 成已存）；不同内容加「 (2)」后缀，绝不覆盖已有文件。
    /// 先拷临时名、校验大小一致才落正式名，拷贝中断不留截断副本。
    /// 归档失败不阻断导入本身，返回是否已在文件区就位。
    @discardableResult
    static func archiveCopy(of source: URL, into directory: URL) -> Bool {
        ensureDirectories()
        let fm = FileManager.default
        let name = source.lastPathComponent
        let sourceSize = fileSize(of: source)
        var sourceHash: String?
        var dest = directory.appendingPathComponent(name)
        var suffix = 2
        while fm.fileExists(atPath: dest.path) {
            if let sourceSize, sourceSize == fileSize(of: dest) {
                if sourceHash == nil { sourceHash = fileHash(source) }
                if let sourceHash, sourceHash == fileHash(dest) {
                    return true // 同一文件已在文件区
                }
            }
            let base = (name as NSString).deletingPathExtension
            let ext = (name as NSString).pathExtension
            dest = directory.appendingPathComponent(
                ext.isEmpty ? "\(base) (\(suffix))"
                            : "\(base) (\(suffix)).\(ext)")
            suffix += 1
        }
        let tmp = directory.appendingPathComponent(
            ".拷贝中-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: tmp) }
        guard (try? fm.copyItem(at: source, to: tmp)) != nil else {
            return false
        }
        if let sourceSize, fileSize(of: tmp) != sourceSize { return false }
        do {
            try fm.moveItem(at: tmp, to: dest)
            return true
        } catch {
            return false
        }
    }

    /// 相册图片没有文件名：按数据头判格式存进「导入的图片」，
    /// 文件名带时间戳 + 随机后缀不撞名。返回落盘路径（失败 nil）。
    @discardableResult
    static func archiveImageData(_ data: Data) -> URL? {
        ensureDirectories()
        let ext: String
        if data.starts(with: [0x89, 0x50, 0x4E, 0x47]) {
            ext = "png"
        } else if data.starts(with: [0xFF, 0xD8]) {
            ext = "jpg"
        } else if data.starts(with: [0x47, 0x49, 0x46]) {
            ext = "gif"
        } else if data.count > 12,
                  String(bytes: data[4..<8], encoding: .ascii) == "ftyp" {
            ext = "heic"
        } else {
            ext = "img"
        }
        // 内容哈希去重：同一张相册图重复选不重复归档。
        let digest = SHA256.hash(data: data)
            .map { String(format: "%02x", $0) }.joined()
        if let existing = try? FileManager.default
            .contentsOfDirectory(at: importedImages,
                                 includingPropertiesForKeys: nil) {
            for url in existing where url.pathExtension.lowercased() == ext {
                if fileHash(url) == digest { return url }
            }
        }
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        let unique = String(UUID().uuidString.prefix(8))
        let name = "相册图片-\(formatter.string(from: Date()))-\(unique).\(ext)"
        let dest = importedImages.appendingPathComponent(name)
        guard !FileManager.default.fileExists(atPath: dest.path) else {
            return dest
        }
        do {
            try data.write(to: dest)
            return dest
        } catch {
            return nil
        }
    }

    /// 旧版导出在 temporaryDirectory/exports：搬到 Documents/导出，
    /// 同名已存在就不覆盖（新导出为准）。
    static func migrateLegacyExports() {
        ensureDirectories()
        let legacy = temporary.appendingPathComponent("exports",
                                                      isDirectory: true)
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
