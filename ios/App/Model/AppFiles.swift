import SwiftUI
import PhotosUI
import UniformTypeIdentifiers
import UIKit
import CryptoKit

// MARK: - 工具

func fmtBytes(_ n: Int64) -> String {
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

