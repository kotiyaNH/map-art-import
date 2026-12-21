import Foundation
import Compression

/// 无第三方库的 zip 解压 / 打包。
///
/// 实现方式：
/// - 解压：读文件尾的 EOCD（含 Zip64 EOCD）定位中央目录，逐条解析中央目录项，
///   再跳到本地文件头流式取出数据。method 0（stored）直接拷贝，method 8（deflate）
///   用系统 Compression 框架的 COMPRESSION_ZLIB 流式 inflate——该算法在 Apple
///   Compression 里是裸 deflate 流（无 zlib 头尾），正好对应 zip 的 method 8。
///   全程 256KB 分块读写、增量算 CRC32 并校验，不把整包读进内存。
/// - 打包：逐文件流式 deflate 到临时文件（同时算 CRC32 与大小），压缩后不划算的
///   文件改存 stored；本地头写真实 CRC / 大小（不用 data descriptor，兼容性最好），
///   最后写中央目录与 EOCD。文件名 UTF-8（flag bit 11），中文模板名 / 文件名安全。
/// - 安全：拒绝绝对路径、`..` 穿越、符号链接条目、加密条目；条目数上限照安卓版。
/// - 限制：打包时单文件或整包超过 4GB 会报错（解压支持 Zip64 读）。基岩存档远小于此。
enum ZipArchive {

    struct ZipError: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    typealias ProgressHandler = (_ stage: String, _ done: Int64, _ total: Int64) -> Void

    private static let maxEntries = 200_000
    // 错误分类文案（与安卓一致）：说清是哪类问题、下一步怎么办，
    // 不再一律「已损坏」。
    static let notZipMessage = "这不是存档包，网易加密存档、解密 zip、.mcworld 三种都能直接选，确认选的是世界存档文件"
    static let truncatedMessage = "存档文件不完整（可能拷贝截断），重新导出一份再试"
    static let corruptMessage = "存档压缩包已损坏，重新导出一份再试"
    private static let chunkSize = 256 * 1024

    // MARK: - 解压

    /// 解压 zip / mcworld 到 dest（dest 会先清空重建）。
    static func unzip(archive: URL, to dest: URL,
                      progress: ProgressHandler? = nil,
                      isCancelled: () -> Bool = { false }) throws {
        let fm = FileManager.default
        let handle = try FileHandle(forReadingFrom: archive)
        defer { try? handle.close() }
        let fileSize = try handle.seekToEnd()
        // 先校验中央目录与剩余空间，再动 dest：选错文件时不毁掉已有副本。
        let entries = try readCentralDirectory(handle: handle, fileSize: fileSize)
        if entries.count > maxEntries {
            throw ZipError(message: "存档文件数量太多了（超过 20 万个），暂时处理不了")
        }
        var totalSize: UInt64 = 0
        for entry in entries {
            totalSize = entry.size > UInt64.max - totalSize
                ? UInt64.max : totalSize + entry.size
        }
        // 留 256MB 余量（照安卓）：解压完还要打包新存档，别把空间占满。
        if let capacity = try? fm.temporaryDirectory.resourceValues(
            forKeys: [.volumeAvailableCapacityForImportantUsageKey]
        ).volumeAvailableCapacityForImportantUsage,
           capacity >= 0 {
            let margin: UInt64 = 256 * 1024 * 1024
            let limit = UInt64(capacity) > margin ? UInt64(capacity) - margin
                : UInt64(capacity)
            if totalSize > limit {
                throw ZipError(message: "存储空间不足，清理一些空间再选这个存档")
            }
        }
        try? fm.removeItem(at: dest)
        try fm.createDirectory(at: dest, withIntermediateDirectories: true)

        let destPath = dest.standardizedFileURL.path
        // iOS 文件系统不区分大小写：zip 里只有大小写不同的两个文件
        // 解压时会互相覆盖丢一个，直接报错比悄悄丢文件强。
        var seenPaths: [String: String] = [:]
        for (index, entry) in entries.enumerated() {
            if isCancelled() { throw ZipError(message: "已取消") }
            progress?("正在解压存档…", Int64(index), Int64(entries.count))
            let rel = try sanitizedRelativePath(entry.name)
            if rel.isEmpty { continue }
            if !entry.isDirectory {
                let folded = rel.lowercased()
                if let previous = seenPaths[folded], previous != rel {
                    throw ZipError(message: "存档里有只有大小写不同的文件，暂时处理不了")
                }
                seenPaths[folded] = rel
            }
            let outURL = dest.appendingPathComponent(rel)
            guard outURL.standardizedFileURL.path.hasPrefix(destPath + "/") else {
                throw ZipError(message: "存档压缩包路径异常，已停止")
            }
            if entry.isDirectory {
                try fm.createDirectory(at: outURL, withIntermediateDirectories: true)
                continue
            }
            try fm.createDirectory(at: outURL.deletingLastPathComponent(),
                                   withIntermediateDirectories: true)
            try extract(entry: entry, handle: handle, to: outURL, isCancelled: isCancelled)
        }
        progress?("正在解压存档…", Int64(entries.count), Int64(entries.count))
    }

    /// 在解压目录里定位存档根（含 db 文件夹和 level.dat），返回根目录与
    /// 原 zip 顶层前缀。逻辑照安卓版：必须 db + level.dat 齐全才算存档根，
    /// 多个候选直接报错，不靠目录遍历顺序瞎选一个。
    static func locateWorldRoot(in dest: URL) throws -> (root: URL, prefix: String) {
        let fm = FileManager.default
        func isWorld(_ url: URL) -> Bool {
            var isDir: ObjCBool = false
            let hasDb = fm.fileExists(atPath: url.appendingPathComponent("db").path,
                                      isDirectory: &isDir) && isDir.boolValue
            return hasDb && fm.fileExists(
                atPath: url.appendingPathComponent("level.dat").path)
        }
        // 与安卓一致：套一到三层文件夹都认，找到存档根不再往里找
        // （存档内部的备份世界不算第二个）；多个候选报错不瞎选。
        var candidates: [(root: URL, prefix: String)] = []
        var visited = 0
        func walk(_ dir: URL, _ depth: Int, _ prefix: String) {
            if isWorld(dir) {
                candidates.append((dir, prefix))
                return
            }
            if depth >= 3 || visited > 10_000 { return }
            visited += 1
            let subs = (try? fm.contentsOfDirectory(
                at: dir, includingPropertiesForKeys: [.isDirectoryKey])) ?? []
            for sub in subs {
                let isDir = (try? sub.resourceValues(
                    forKeys: [.isDirectoryKey]))?.isDirectory ?? false
                if isDir {
                    walk(sub, depth + 1, prefix + sub.lastPathComponent + "/")
                }
            }
        }
        walk(dest, 0, "")
        if candidates.count == 1 { return candidates[0] }
        if candidates.count > 1 {
            throw ZipError(message: "压缩包里有多个存档，请只保留一个再选")
        }
        throw ZipError(message: "压缩包里没找到存档数据（db 文件夹和 level.dat），确认选的是世界存档（网易加密 / 解密 zip / .mcworld 都可以）")
    }

    // MARK: - 打包

    /// 把目录打包成 zip，条目名带 prefix（还原原 zip 的顶层文件夹）。
    /// 先写同目录临时文件、成功才换成正式名：失败/取消不留半截 zip，
    /// 也不会毁掉上一次打包好的导出（照安卓版）。
    /// fileOverride：导出网易加密版时把 db 明文文件顶替成加密临时文件
    /// 进包（参数为条目相对路径与原文件，返回顶替文件或 nil 用原文件；
    /// 顶替文件打包后由本函数删除）。工作副本始终保持明文。
    static func zipDirectory(root: URL, prefix: String, to outFile: URL,
                             progress: ProgressHandler? = nil,
                             isCancelled: () -> Bool = { false },
                             fileOverride: ((String, URL) throws -> URL?)? = nil) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: outFile.deletingLastPathComponent(),
                               withIntermediateDirectories: true)
        let tmpFile = outFile.deletingLastPathComponent()
            .appendingPathComponent(".打包中-\(UUID().uuidString).zip")
        defer { try? fm.removeItem(at: tmpFile) }
        try writeZip(root: root, prefix: prefix, to: tmpFile,
                     progress: progress, isCancelled: isCancelled,
                     fileOverride: fileOverride)
        try? fm.removeItem(at: outFile)
        try fm.moveItem(at: tmpFile, to: outFile)
    }

    /// 打包预检统计：整目录条目数（文件+文件夹，与 writeZip 收集口径一致）
    /// 与未压缩总字节。选存档时后台算一次，导入前查超限。
    static func packStats(root: URL) -> (entries: Int, bytes: Int64) {
        let fm = FileManager.default
        var entries = 0
        var bytes: Int64 = 0
        guard let enumerator = fm.enumerator(
            at: root,
            includingPropertiesForKeys: [.isRegularFileKey, .isDirectoryKey,
                                         .fileSizeKey],
            options: []) else { return (0, 0) }
        for case let url as URL in enumerator {
            let values = try? url.resourceValues(
                forKeys: [.isRegularFileKey, .isDirectoryKey, .fileSizeKey])
            if values?.isDirectory == true || values?.isRegularFile == true {
                entries += 1
                if values?.isRegularFile == true {
                    bytes += Int64(values?.fileSize ?? 0)
                }
            }
        }
        return (entries, bytes)
    }

    /// 打包上限预检：条目 >65535（EOCD 计数上限）或体积 ≥4GB
    /// （32 位大小/偏移上限）提前抛错。prefix 非空时多一个顶层文件夹条目。
    static func checkPackable(root: URL, prefix: String) throws {
        let stats = packStats(root: root)
        let entries = stats.entries + (prefix.isEmpty ? 0 : 1)
        if entries > 65_535 || stats.bytes >= 4_294_967_295 {
            throw ZipError(message: "这个存档太大了（文件数或体积超限），暂时打包不了，换个小一点的存档试试")
        }
    }

    private static func writeZip(root: URL, prefix: String, to outFile: URL,
                                 progress: ProgressHandler?,
                                 isCancelled: () -> Bool,
                                 fileOverride: ((String, URL) throws -> URL?)? = nil) throws {
        let fm = FileManager.default
        fm.createFile(atPath: outFile.path, contents: nil)
        let out = try FileHandle(forWritingTo: outFile)
        defer { try? out.close() }

        // 收集文件和文件夹（相对路径排序，输出稳定）。空文件夹也要打包，
        // 不能只收普通文件把空目录丢掉（照安卓整目录打包）。
        var files: [(url: URL, rel: String, isDirectory: Bool)] = []
        if !prefix.isEmpty {
            files.append((root, prefix, true))
        }
        let rootPath = root.standardizedFileURL.path
        var enumError: Error?
        if let enumerator = fm.enumerator(
            at: root,
            includingPropertiesForKeys: [.isRegularFileKey, .isDirectoryKey],
            options: [],
            errorHandler: { _, error in
                enumError = error
                return false
            }) {
            for case let url as URL in enumerator {
                let values = try? url.resourceValues(
                    forKeys: [.isRegularFileKey, .isDirectoryKey])
                let isFile = values?.isRegularFile ?? false
                let isDir = values?.isDirectory ?? false
                let path = url.standardizedFileURL.path
                guard path.hasPrefix(rootPath + "/") else { continue }
                let rel = String(path.dropFirst(rootPath.count + 1))
                if isDir {
                    files.append((url, prefix + rel + "/", true))
                } else if isFile {
                    files.append((url, prefix + rel, false))
                } else {
                    // 符号链接等特殊文件打包不了：报错，不能悄悄丢掉。
                    throw ZipError(message: "存档副本里有处理不了的文件，已停止打包")
                }
            }
        }
        if enumError != nil {
            throw ZipError(message: "存档副本读取失败，已停止打包")
        }
        files.sort { $0.rel < $1.rel }
        if files.count > 65_535 {
            throw ZipError(message: "存档文件太多，暂时打包不了")
        }

        struct Central {
            var name: Data; var method: UInt16; var crc: UInt32
            var compSize: UInt32; var size: UInt32
            var dosTime: UInt16; var dosDate: UInt16; var localOffset: UInt32
            var isDirectory: Bool
        }
        var centrals: [Central] = []
        var offset: UInt64 = 0

        for (index, file) in files.enumerated() {
            if isCancelled() { throw ZipError(message: "已取消") }
            progress?("正在打包新存档…", Int64(index), Int64(files.count))
            // 顶替文件（加密 db 临时副本）：大小/压缩/数据都按顶替文件算，
            // 条目名仍是原相对路径；顶替文件本轮结束删除。
            let overrideURL = file.isDirectory ? nil
                : try fileOverride?(file.rel, file.url)
            defer {
                if let overrideURL { try? fm.removeItem(at: overrideURL) }
            }
            let sourceURL = overrideURL ?? file.url
            let attrs = try fm.attributesOfItem(atPath: sourceURL.path)
            let size = file.isDirectory ? 0
                : (attrs[.size] as? NSNumber)?.uint64Value ?? 0
            if size >= 0xFFFF_FFFF || offset >= 0xFFFF_FFFF {
                throw ZipError(message: "存档太大了，暂时打包不了")
            }
            let modDate = attrs[.modificationDate] as? Date ?? Date()
            let (dosTime, dosDate) = dosDateTime(modDate)
            let nameData = Data(file.rel.utf8)
            if nameData.count > 65_535 {
                throw ZipError(message: "存档里有文件路径太长，暂时打包不了")
            }

            // 文件夹条目没有数据；文件先流式压缩到临时文件，
            // 拿到 CRC 与压缩大小再写本地头
            let tmp = fm.temporaryDirectory
                .appendingPathComponent("mapart-zip-\(UUID().uuidString).tmp")
            defer { try? fm.removeItem(at: tmp) }
            var crc: UInt32 = 0
            var compSize: UInt64 = 0
            if !file.isDirectory {
                (crc, compSize) = try deflateFile(from: sourceURL, to: tmp,
                                                  isCancelled: isCancelled)
            }
            let useStored = file.isDirectory || (size > 0 && compSize >= size)
            let method: UInt16 = useStored ? 0 : 8
            let storedCompSize = useStored ? size : compSize

            var header = Data()
            header.appendLE(UInt32(0x0403_4b50))       // 本地文件头签名
            header.appendLE(UInt16(20))                // 解压所需版本
            header.appendLE(UInt16(0x0800))            // flag: UTF-8 文件名
            header.appendLE(method)
            header.appendLE(dosTime)
            header.appendLE(dosDate)
            header.appendLE(crc)
            header.appendLE(UInt32(storedCompSize))
            header.appendLE(UInt32(size))
            header.appendLE(UInt16(nameData.count))
            header.appendLE(UInt16(0))                 // extra 长度
            header.append(nameData)
            try out.write(contentsOf: header)

            if !file.isDirectory {
                let payload = useStored ? sourceURL : tmp
                let payloadHandle = try FileHandle(forReadingFrom: payload)
                while let chunk = try payloadHandle.read(upToCount: chunkSize), !chunk.isEmpty {
                    try out.write(contentsOf: chunk)
                }
                try? payloadHandle.close()
            }

            centrals.append(Central(name: nameData, method: method, crc: crc,
                                    compSize: UInt32(storedCompSize), size: UInt32(size),
                                    dosTime: dosTime, dosDate: dosDate,
                                    localOffset: UInt32(offset),
                                    isDirectory: file.isDirectory))
            offset += UInt64(header.count) + storedCompSize
        }

        let cdOffset = offset
        if cdOffset >= 0xFFFF_FFFF {
            throw ZipError(message: "存档太大了，暂时打包不了")
        }
        for c in centrals {
            var cd = Data()
            cd.appendLE(UInt32(0x0201_4b50))           // 中央目录签名
            cd.appendLE(UInt16(20))                    // 制作版本
            cd.appendLE(UInt16(20))                    // 解压所需版本
            cd.appendLE(UInt16(0x0800))
            cd.appendLE(c.method)
            cd.appendLE(c.dosTime)
            cd.appendLE(c.dosDate)
            cd.appendLE(c.crc)
            cd.appendLE(c.compSize)
            cd.appendLE(c.size)
            cd.appendLE(UInt16(c.name.count))
            cd.appendLE(UInt16(0))                     // extra
            cd.appendLE(UInt16(0))                     // comment
            cd.appendLE(UInt16(0))                     // disk start
            cd.appendLE(UInt16(0))                     // internal attrs
            // external attrs: 普通文件 0644 / 文件夹 0755
            cd.appendLE(UInt32(c.isDirectory ? 0o040755 : 0o100644) << 16)
            cd.appendLE(c.localOffset)
            cd.append(c.name)
            try out.write(contentsOf: cd)
            offset += UInt64(cd.count)
        }

        if offset - cdOffset >= 0xFFFF_FFFF {
            throw ZipError(message: "存档太大了，暂时打包不了")
        }
        var eocd = Data()
        eocd.appendLE(UInt32(0x0605_4b50))
        eocd.appendLE(UInt16(0))                       // 本盘号
        eocd.appendLE(UInt16(0))                       // 中央目录起始盘
        eocd.appendLE(UInt16(centrals.count))
        eocd.appendLE(UInt16(centrals.count))
        eocd.appendLE(UInt32(offset - cdOffset))       // 中央目录大小
        eocd.appendLE(UInt32(cdOffset))
        eocd.appendLE(UInt16(0))                       // 注释长度
        try out.write(contentsOf: eocd)
        progress?("正在打包新存档…", Int64(files.count), Int64(files.count))
    }

    // MARK: - 中央目录解析

    private struct Entry {
        var name: String
        var method: UInt16
        var crc: UInt32
        var compSize: UInt64
        var size: UInt64
        var localOffset: UInt64
        var isDirectory: Bool
    }

    private static func readCentralDirectory(handle: FileHandle, fileSize: UInt64) throws -> [Entry] {
        // 先看文件头：不是 PK 开头根本不是 zip（网易原档/选错文件），
        // 与「是 zip 但截断」分开报，别一律说损坏。
        try handle.seek(toOffset: 0)
        let head = (try? handle.read(upToCount: 4)) ?? nil
        let isPK = head != nil && head!.count >= 2
            && head![0] == 0x50 && head![1] == 0x4B
        if !isPK { throw ZipError(message: notZipMessage) }
        if fileSize < 22 { throw ZipError(message: truncatedMessage) }
        let tailLen = min(fileSize, UInt64(22 + 65_535))
        try handle.seek(toOffset: fileSize - tailLen)
        guard let tail = try handle.read(upToCount: Int(tailLen)), tail.count == Int(tailLen) else {
            throw ZipError(message: "存档文件读不出来")
        }
        // 从尾部向前找 EOCD 签名
        var eocdPos: Int? = nil
        var i = tail.count - 22
        while i >= 0 {
            if tail.u32(at: i) == 0x0605_4b50,
               i + 22 + Int(tail.u16(at: i + 20)) == tail.count {
                eocdPos = i
                break
            }
            i -= 1
        }
        guard let eocd = eocdPos else {
            // 头是 PK 却找不到结尾目录：文件没拷全/导出中断。
            throw ZipError(message: truncatedMessage)
        }
        var totalEntries = UInt64(tail.u16(at: eocd + 10))
        var cdSize = UInt64(tail.u32(at: eocd + 12))
        var cdOffset = UInt64(tail.u32(at: eocd + 16))
        let eocdAbs = fileSize - tailLen + UInt64(eocd)

        // Zip64：EOCD 前面有 locator 时读 Zip64 EOCD
        if totalEntries == 0xFFFF || cdOffset == 0xFFFF_FFFF {
            let locatorPos = eocd - 20
            guard locatorPos >= 0, tail.u32(at: locatorPos) == 0x0706_4b50 else {
                throw ZipError(message: "存档压缩包已损坏，重新导出一份再试")
            }
            let zip64Offset = tail.u64(at: locatorPos + 8)
            try handle.seek(toOffset: zip64Offset)
            guard let z64 = try handle.read(upToCount: 56), z64.count == 56,
                  z64.u32(at: 0) == 0x0606_4b50 else {
                throw ZipError(message: "存档压缩包已损坏，重新导出一份再试")
            }
            totalEntries = z64.u64(at: 32)
            cdSize = z64.u64(at: 40)
            cdOffset = z64.u64(at: 48)
        }
        if totalEntries > UInt64(maxEntries) {
            throw ZipError(message: "存档文件数量太多了（超过 20 万个），暂时处理不了")
        }

        // 前缀数据兼容：有些打包工具在 zip 前拼了数据，中央目录/本地头
        // 偏移整体差一个常数。按 EOCD 位置反推实际目录起点校正，
        // 校正后签名对不上才是真损坏。
        var shift: Int64 = 0
        if cdSize > 0, eocdAbs >= cdSize {
            let expected = eocdAbs - cdSize
            if expected != cdOffset {
                // Zip64 时目录与 EOCD 之间隔着 locator+记录（76 字节），
                // expected 会偏小；只在校正点确有中央目录签名时才采用。
                try handle.seek(toOffset: expected)
                let probe = (try? handle.read(upToCount: 4)) ?? nil
                if probe != nil && probe!.count == 4
                    && probe!.u32(at: 0) == 0x0201_4b50 {
                    shift = Int64(expected) - Int64(cdOffset)
                    cdOffset = expected
                }
            }
        }
        try handle.seek(toOffset: cdOffset)
        var entries: [Entry] = []
        entries.reserveCapacity(Int(totalEntries))
        for _ in 0..<totalEntries {
            guard let fixed = try handle.read(upToCount: 46), fixed.count == 46,
                  fixed.u32(at: 0) == 0x0201_4b50 else {
                throw ZipError(message: corruptMessage)
            }
            let flags = fixed.u16(at: 8)
            let method = fixed.u16(at: 10)
            let crc = fixed.u32(at: 16)
            var compSize = UInt64(fixed.u32(at: 20))
            var size = UInt64(fixed.u32(at: 24))
            let nameLen = Int(fixed.u16(at: 28))
            let extraLen = Int(fixed.u16(at: 30))
            let commentLen = Int(fixed.u16(at: 32))
            let extAttrs = fixed.u32(at: 38)
            var localOffset = UInt64(fixed.u32(at: 42))

            guard let nameData = try handle.read(upToCount: nameLen), nameData.count == nameLen,
                  let extra = try handle.read(upToCount: extraLen), extra.count == extraLen else {
                throw ZipError(message: corruptMessage)
            }
            if commentLen > 0 {
                _ = try handle.read(upToCount: commentLen)
            }

            // Zip64 extra（0x0001）：按 size、compSize、localOffset 顺序补哨兵值
            var p = 0
            while p + 4 <= extra.count {
                let tag = extra.u16(at: p)
                let len = Int(extra.u16(at: p + 2))
                guard p + 4 + len <= extra.count else {
                    throw ZipError(message: corruptMessage)
                }
                if tag == 0x0001 {
                    var q = p + 4
                    let end = p + 4 + len
                    func zip64Value() throws -> UInt64 {
                        guard q + 8 <= end else {
                            throw ZipError(message: corruptMessage)
                        }
                        defer { q += 8 }
                        return extra.u64(at: q)
                    }
                    if size == 0xFFFF_FFFF { size = try zip64Value() }
                    if compSize == 0xFFFF_FFFF { compSize = try zip64Value() }
                    if localOffset == 0xFFFF_FFFF { localOffset = try zip64Value() }
                }
                p += 4 + len
            }

            if flags & 0x0001 != 0 {
                throw ZipError(message: "这个压缩包带密码，先去掉密码重新打包再选（网易加密存档不用去密码，可直接选）")
            }
            // 符号链接条目直接拒绝，防解压逃逸
            let unixMode = extAttrs >> 16
            if unixMode & 0o170000 == 0o120000 {
                throw ZipError(message: "存档压缩包路径异常，已停止")
            }
            let name = String(bytes: nameData, encoding: .utf8)
                ?? String(bytes: nameData, encoding: .isoLatin1) ?? ""
            entries.append(Entry(name: name, method: method, crc: crc,
                                 compSize: compSize, size: size,
                                 localOffset: UInt64(max(0, Int64(localOffset) + shift)),
                                 isDirectory: name.hasSuffix("/")))
        }
        return entries
    }

    private static func extract(entry: Entry, handle: FileHandle, to outURL: URL,
                                isCancelled: () -> Bool) throws {
        try handle.seek(toOffset: entry.localOffset)
        guard let fixed = try handle.read(upToCount: 30), fixed.count == 30,
              fixed.u32(at: 0) == 0x0403_4b50 else {
            throw ZipError(message: corruptMessage)
        }
        let nameLen = Int(fixed.u16(at: 26))
        let extraLen = Int(fixed.u16(at: 28))
        try handle.seek(toOffset: entry.localOffset + 30 + UInt64(nameLen + extraLen))

        FileManager.default.createFile(atPath: outURL.path, contents: nil)
        let out = try FileHandle(forWritingTo: outURL)
        defer { try? out.close() }

        var crc = CRC32()
        var written: UInt64 = 0
        var remaining = entry.compSize

        func feedInput() throws -> Data? {
            if remaining == 0 { return nil }
            let want = Int(min(UInt64(chunkSize), remaining))
            guard let data = try handle.read(upToCount: want), !data.isEmpty else {
                throw ZipError(message: corruptMessage)
            }
            remaining -= UInt64(data.count)
            return data
        }

        switch entry.method {
        case 0: // stored
            while let data = try feedInput() {
                if isCancelled() { throw ZipError(message: "已取消") }
                crc.update(data)
                written += UInt64(data.count)
                // 头里声明的大小是上限：超了就是损坏/膨胀包，别写满磁盘。
                if written > entry.size {
                    throw ZipError(message: corruptMessage)
                }
                try out.write(contentsOf: data)
            }
        case 8: // deflate
            try inflate(feedInput: feedInput, isCancelled: isCancelled) { data in
                crc.update(data)
                written += UInt64(data.count)
                if written > entry.size {
                    throw ZipError(message: corruptMessage)
                }
                try out.write(contentsOf: data)
            }
        default:
            throw ZipError(message: "这个压缩包用了不支持的压缩方式，重新导出为 zip/.mcworld 再试")
        }

        if written != entry.size || crc.value != entry.crc {
            throw ZipError(message: corruptMessage)
        }
    }

    // MARK: - Compression 流式编解码

    /// 流式 inflate：feedInput 逐块给压缩数据，emit 逐块收解压数据。
    private static func inflate(feedInput: () throws -> Data?,
                                isCancelled: () -> Bool,
                                emit: (Data) throws -> Void) throws {
        var stream = compression_stream(
            dst_ptr: UnsafeMutablePointer<UInt8>(bitPattern: 1)!,
            dst_size: 0,
            src_ptr: UnsafePointer<UInt8>(bitPattern: 1)!,
            src_size: 0,
            state: nil)
        guard compression_stream_init(&stream, COMPRESSION_STREAM_DECODE,
                                      COMPRESSION_ZLIB) == COMPRESSION_STATUS_OK else {
            throw ZipError(message: "解压初始化失败")
        }
        defer { compression_stream_destroy(&stream) }

        var input = Data()
        var inputOffset = 0
        var inputExhausted = false
        var dst = [UInt8](repeating: 0, count: chunkSize)
        while true {
            if isCancelled() { throw ZipError(message: "已取消") }
            if inputOffset >= input.count && !inputExhausted {
                if let next = try feedInput() {
                    input = next
                    inputOffset = 0
                } else {
                    inputExhausted = true
                }
            }
            let available = input.count - inputOffset
            var consumed = 0
            var producedTotal = 0
            let status: compression_status = try input.withUnsafeBytes { srcBuf in
                try dst.withUnsafeMutableBufferPointer { dstBuf in
                    let base = srcBuf.baseAddress?.assumingMemoryBound(to: UInt8.self)
                    stream.src_ptr = base.map { $0 + inputOffset }
                        ?? UnsafePointer<UInt8>(bitPattern: 1)!
                    stream.src_size = available
                    stream.dst_ptr = dstBuf.baseAddress!
                    stream.dst_size = dstBuf.count
                    let flags: Int32 = inputExhausted ? Int32(COMPRESSION_STREAM_FINALIZE.rawValue) : 0
                    let st = compression_stream_process(&stream, flags)
                    consumed = available - stream.src_size
                    let produced = dstBuf.count - stream.dst_size
                    producedTotal = produced
                    if produced > 0 {
                        try emit(Data(bytes: dstBuf.baseAddress!, count: produced))
                    }
                    return st
                }
            }
            inputOffset += consumed
            switch status {
            case COMPRESSION_STATUS_OK:
                if consumed == 0 && producedTotal == 0 {
                    // 没吃输入也没出输出还报 OK：继续循环只会空转。
                    throw ZipError(message: corruptMessage)
                }
            case COMPRESSION_STATUS_END:
                return
            default:
                throw ZipError(message: corruptMessage)
            }
        }
    }

    /// 流式 deflate 一个文件到临时文件，返回原文件 CRC32 与压缩后大小。
    private static func deflateFile(from src: URL, to dst: URL,
                                    isCancelled: () -> Bool) throws -> (crc: UInt32, compSize: UInt64) {
        let fm = FileManager.default
        fm.createFile(atPath: dst.path, contents: nil)
        let input = try FileHandle(forReadingFrom: src)
        let output = try FileHandle(forWritingTo: dst)
        defer { try? input.close(); try? output.close() }

        var stream = compression_stream(
            dst_ptr: UnsafeMutablePointer<UInt8>(bitPattern: 1)!,
            dst_size: 0,
            src_ptr: UnsafePointer<UInt8>(bitPattern: 1)!,
            src_size: 0,
            state: nil)
        guard compression_stream_init(&stream, COMPRESSION_STREAM_ENCODE,
                                      COMPRESSION_ZLIB) == COMPRESSION_STATUS_OK else {
            throw ZipError(message: "打包初始化失败")
        }
        defer { compression_stream_destroy(&stream) }

        var crc = CRC32()
        var compSize: UInt64 = 0
        var chunk = Data()
        var chunkOffset = 0
        var inputExhausted = false
        var dstBuf = [UInt8](repeating: 0, count: chunkSize)
        while true {
            if isCancelled() { throw ZipError(message: "已取消") }
            if chunkOffset >= chunk.count && !inputExhausted {
                if let next = try input.read(upToCount: chunkSize), !next.isEmpty {
                    chunk = next
                    chunkOffset = 0
                    crc.update(next)
                } else {
                    inputExhausted = true
                    chunk = Data()
                    chunkOffset = 0
                }
            }
            let available = chunk.count - chunkOffset
            var consumed = 0
            var producedTotal = 0
            let status: compression_status = try chunk.withUnsafeBytes { srcBuf in
                try dstBuf.withUnsafeMutableBufferPointer { buf in
                    let base = srcBuf.baseAddress?.assumingMemoryBound(to: UInt8.self)
                    stream.src_ptr = base.map { $0 + chunkOffset }
                        ?? UnsafePointer<UInt8>(bitPattern: 1)!
                    stream.src_size = available
                    stream.dst_ptr = buf.baseAddress!
                    stream.dst_size = buf.count
                    let flags: Int32 = inputExhausted ? Int32(COMPRESSION_STREAM_FINALIZE.rawValue) : 0
                    let st = compression_stream_process(&stream, flags)
                    consumed = available - stream.src_size
                    let produced = buf.count - stream.dst_size
                    producedTotal = produced
                    if produced > 0 {
                        compSize += UInt64(produced)
                        try output.write(contentsOf: Data(bytes: buf.baseAddress!, count: produced))
                    }
                    return st
                }
            }
            chunkOffset += consumed
            switch status {
            case COMPRESSION_STATUS_OK:
                if consumed == 0 && producedTotal == 0 {
                    throw ZipError(message: "打包失败")
                }
                continue
            case COMPRESSION_STATUS_END:
                return (crc.value, compSize)
            default:
                throw ZipError(message: "打包失败")
            }
        }
    }

    // MARK: - 工具

    /// 路径穿越防护：拒绝绝对路径与 `..`，统一用 `/` 分隔（照安卓版 canonical 检查的意图）。
    private static func sanitizedRelativePath(_ name: String) throws -> String {
        let normalized = name.replacingOccurrences(of: "\\", with: "/")
        if normalized.hasPrefix("/") {
            throw ZipError(message: "存档压缩包路径异常，已停止")
        }
        var parts: [String] = []
        for part in normalized.split(separator: "/", omittingEmptySubsequences: true) {
            if part == ".." {
                throw ZipError(message: "存档压缩包路径异常，已停止")
            }
            if part != "." { parts.append(String(part)) }
        }
        return parts.joined(separator: "/")
    }

    private static func dosDateTime(_ date: Date) -> (time: UInt16, date: UInt16) {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone.current
        let c = cal.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
        let year = max(1980, min(2107, c.year ?? 1980))
        let dosDate = UInt16((year - 1980) << 9 | (c.month ?? 1) << 5 | (c.day ?? 1))
        let dosTime = UInt16((c.hour ?? 0) << 11 | (c.minute ?? 0) << 5 | ((c.second ?? 0) / 2))
        return (dosTime, dosDate)
    }
}

// MARK: - CRC32（IEEE，zip 标准）

struct CRC32 {
    private var state: UInt32 = 0xFFFF_FFFF
    var value: UInt32 { state ^ 0xFFFF_FFFF }

    private static let table: [UInt32] = (0..<256).map { i in
        var c = UInt32(i)
        for _ in 0..<8 {
            c = (c & 1) != 0 ? (0xEDB8_8320 ^ (c >> 1)) : (c >> 1)
        }
        return c
    }

    mutating func update(_ data: Data) {
        var s = state
        for byte in data {
            s = CRC32.table[Int((s ^ UInt32(byte)) & 0xFF)] ^ (s >> 8)
        }
        state = s
    }
}

// MARK: - 小端读写

private extension Data {
    func u16(at offset: Int) -> UInt16 {
        UInt16(self[offset]) | (UInt16(self[offset + 1]) << 8)
    }
    func u32(at offset: Int) -> UInt32 {
        UInt32(u16(at: offset)) | (UInt32(u16(at: offset + 2)) << 16)
    }
    func u64(at offset: Int) -> UInt64 {
        UInt64(u32(at: offset)) | (UInt64(u32(at: offset + 4)) << 32)
    }
    mutating func appendLE(_ v: UInt16) {
        append(UInt8(v & 0xFF)); append(UInt8((v >> 8) & 0xFF))
    }
    mutating func appendLE(_ v: UInt32) {
        appendLE(UInt16(v & 0xFFFF)); appendLE(UInt16((v >> 16) & 0xFFFF))
    }
}
