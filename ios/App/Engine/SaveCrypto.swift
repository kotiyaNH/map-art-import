//
//  SaveCrypto.swift
//  地图画导入
//
//  网易存档加解密核心：移植自存档解密（kotiyaNH/save-decrypt）iOS 版
//  DecryptEngine.swift 的核心算法——LevelDB 文件（db/CURRENT、
//  MANIFEST-*、*.ldb、*.sst、LOCK）前加 4 字节魔数头 0x801D3001、
//  正文用 8 字节密钥循环 XOR；默认密钥为 ASCII "88329851"，
//  默认密钥解不出 CURRENT 时用已知明文 "MANIFEST" 反推自定义密钥。
//  *.log 在网易存档里是明文，不加密、不解密、不判魔数（样本验证，
//  与存档解密口径一致）；LOCK 只判魔数/解密，加密时不加魔数头。
//
//  本文件以 GNU 通用公共许可证第 3 版（GPL-3.0）发布：
//  你可以自由使用、复制、修改和分发本文件，但分发修改版时必须
//  同样以 GPL-3.0 开源并保留本声明。许可证全文见
//  https://www.gnu.org/licenses/gpl-3.0.html
//  本程序不提供任何担保。
//

import Foundation

/// 存档格式三选一：导入按 db 文件魔数自动识别（不看后缀，
/// 解密 zip 与 .mcworld 内容同为明文，靠后缀区分默认导出名），
/// 导出默认跟随导入格式，可在完成页改选。
enum SaveFormat: Int, CaseIterable, Hashable {
    /// 网易加密版：db 文件带魔数头 + XOR，导出 .zip。
    case neteaseEncrypted
    /// 解密 zip：明文通用压缩包。
    case decryptedZip
    /// 国际版 .mcworld：明文快速导入文件。
    case mcworld

    /// 完成页导出选项名（照预览文案）。
    var exportLabel: String {
        switch self {
        case .neteaseEncrypted: return "网易加密版"
        case .decryptedZip: return "解密 zip"
        case .mcworld: return "国际版 .mcworld"
        }
    }

    /// 完成页三选一按钮短名（窄屏不截断）。
    var shortLabel: String {
        switch self {
        case .neteaseEncrypted: return "网易加密"
        case .decryptedZip: return "解密 zip"
        case .mcworld: return ".mcworld"
        }
    }

    /// 导入识别结果名（照预览文案）。
    var importLabel: String {
        switch self {
        case .neteaseEncrypted: return "网易加密存档"
        case .decryptedZip: return "解密 zip"
        case .mcworld: return "国际版 .mcworld"
        }
    }

    /// 导出选项副文案（照预览）。
    var exportDetail: String {
        switch self {
        case .neteaseEncrypted: return "加密回网易格式"
        case .decryptedZip: return "通用压缩包"
        case .mcworld: return "双击快速导入"
        }
    }

    var isEncrypted: Bool { self == .neteaseEncrypted }

    /// 导出文件名：海报1-地图画-加密.zip / 海报1-地图画.zip /
    /// 海报1-地图画.mcworld（base 为清理过的原存档名）。
    func outputFileName(base: String) -> String {
        switch self {
        case .neteaseEncrypted: return "\(base)-地图画-加密.zip"
        case .decryptedZip: return "\(base)-地图画.zip"
        case .mcworld: return "\(base)-地图画.mcworld"
        }
    }
}

/// 写到哪里：默认另外导出（原存档不动）；直接注入只对应用文件区内
/// 的文件开放，注入前自动备份 .bak、临时校验、原子替换、失败回滚。
enum SaveWriteMode: Hashable {
    case exportCopy
    case inject
}

enum SaveCrypto {

    static let magic: [UInt8] = [0x80, 0x1D, 0x30, 0x01]
    /// 旧版加密头（AES CFB8，存档解密同样无法解密），检测到明确报错。
    static let oldMagic: [UInt8] = [0x90, 0x1D, 0x30, 0x01]
    static let defaultKey: [UInt8] = Array("88329851".utf8)

    /// db/CURRENT 正常只有几十字节；超过 64KB 必然异常，
    /// 完整读入反推密钥前先拦（与存档解密同口径）。
    static let maxCurrentSize = 64 * 1024

    private static let chunkSize = 256 * 1024

    struct CryptoError: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    // MARK: - 文件名口径（与存档解密 DecryptEngine 一致）

    /// MANIFEST-<数字> 才算 LevelDB 的 MANIFEST 名。
    static func isManifestName(_ name: String) -> Bool {
        let lower = name.lowercased()
        guard lower.hasPrefix("manifest-") else { return false }
        let digits = lower.dropFirst("manifest-".count)
        return !digits.isEmpty && digits.unicodeScalars.allSatisfy {
            $0.value >= 0x30 && $0.value <= 0x39
        }
    }

    /// db/ 直接子文件中需要判魔数/解密 XOR 的一类：
    /// CURRENT / MANIFEST-* / LOCK / *.ldb / *.sst。
    /// *.log 是明文，不判魔数，明文 log 前 4 字节恰好撞魔数
    /// 也不能被 XOR 损坏或误报已加密。
    static func isMagicCheckedDbFile(name: String) -> Bool {
        let lower = name.lowercased()
        return lower == "current"
            || lower == "lock"
            || isManifestName(name)
            || (lower.hasSuffix(".ldb") && lower.count > 4)
            || (lower.hasSuffix(".sst") && lower.count > 4)
    }

    /// 加密时加魔数头的一类：CURRENT / MANIFEST-* / *.ldb / *.sst
    /// （LOCK 与 *.log 不加密，与存档解密加密口径一致）。
    static func shouldEncryptDbFile(name: String) -> Bool {
        let lower = name.lowercased()
        return lower == "current"
            || isManifestName(name)
            || (lower.hasSuffix(".ldb") && lower.count > 4)
            || (lower.hasSuffix(".sst") && lower.count > 4)
    }

    /// CURRENT 全文校验：恰好是 MANIFEST-<数字> 加可选的单个换行
    /// （\n 或 \r\n），全串锚定。合法时返回所指 MANIFEST 文件名。
    static func validatedManifestName(fromCurrent data: Data) -> String? {
        guard let text = String(bytes: data, encoding: .utf8) else {
            return nil
        }
        var body = text
        if body.hasSuffix("\r\n") {
            // "\r\n" 在 Swift 里是单个 Character（字形簇），
            // removeLast(2) 会连带删掉 MANIFEST 编号的最后一位
            body.removeLast()
        } else if body.hasSuffix("\n") {
            body.removeLast()
        }
        guard isManifestName(body), body.hasPrefix("MANIFEST-") else {
            return nil
        }
        return body
    }

    // MARK: - 密钥（默认密钥 + CURRENT 已知明文反推）

    private static func isEncryptedHead(_ head: Data) -> Bool {
        head.count >= magic.count && Array(head.prefix(magic.count)) == magic
    }

    private static func xor(_ data: Data, key: [UInt8]) -> Data {
        var result = Data(data)
        guard !key.isEmpty, !result.isEmpty else { return result }
        result.withUnsafeMutableBytes { buffer in
            guard let base = buffer.bindMemory(to: UInt8.self).baseAddress
            else { return }
            for index in 0..<buffer.count {
                base[index] ^= key[index % key.count]
            }
        }
        return result
    }

    /// 从加密的 CURRENT 解出密钥：先试默认密钥，解不出再用
    /// 已知明文 "MANIFEST" 反推自定义密钥并回验 "MANIFEST-" 前缀。
    /// 拿不到加密的 CURRENT 时不能盲用默认密钥——自定义密钥存档
    /// 会被 XOR 成垃圾还报成功。
    static func resolveKey(currentData: Data?) throws -> [UInt8] {
        guard let currentData, isEncryptedHead(currentData) else {
            throw CryptoError(
                message: "无法识别这个存档的加密密钥，可能不是网易版存档，或格式已更新。")
        }
        let payload = currentData.dropFirst(magic.count)
        let plain = xor(payload, key: defaultKey)
        if plain.starts(with: Array("MANIFEST-".utf8)) {
            return defaultKey
        }
        // 自定义密钥：CURRENT 明文必以 "MANIFEST" 开头，反推 8 字节密钥。
        // 正文恰好 8 字节时反推校验恒真，任何内容都会得到假密钥；
        // 至少 9 字节才可反推。
        guard payload.count >= 9 else {
            throw CryptoError(
                message: "无法识别这个存档的加密密钥，可能不是网易版存档，或格式已更新。")
        }
        let known = Array("MANIFEST".utf8)
        let derived = zip(payload.prefix(8), known).map { $0 ^ $1 }
        let check = xor(payload, key: derived)
        guard check.starts(with: Array("MANIFEST-".utf8)) else {
            throw CryptoError(
                message: "无法识别这个存档的加密密钥，可能不是网易版存档，或格式已更新。")
        }
        return derived
    }

    // MARK: - db 目录识别（按魔数分流，不看后缀）

    struct Inspection {
        /// db 里有带魔数头的 LevelDB 文件（网易加密）。
        var encrypted: Bool
        /// 解密/回加密用的密钥（明文存档为 nil，导出加密时用默认密钥）。
        var key: [UInt8]?
        /// 带魔数头的文件名（db 直接子文件，实际大小写）。
        var encryptedFileNames: [String]
    }

    private static func regularFiles(in dir: URL) -> [(name: String, url: URL, size: Int64)] {
        let fm = FileManager.default
        guard let items = try? fm.contentsOfDirectory(
            at: dir, includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey]
        ) else { return [] }
        var result: [(name: String, url: URL, size: Int64)] = []
        for item in items {
            let values = try? item.resourceValues(
                forKeys: [.isRegularFileKey, .fileSizeKey])
            guard values?.isRegularFile == true else { continue }
            result.append((item.lastPathComponent, item,
                           Int64(values?.fileSize ?? 0)))
        }
        return result
    }

    private static func readHead(_ url: URL, count: Int) throws -> Data {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        return try handle.read(upToCount: count) ?? Data()
    }

    private static func levelDatSize(worldRoot: URL) -> Int64 {
        let url = worldRoot.appendingPathComponent("level.dat")
        let size = (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize
        return Int64(size ?? 0)
    }

    /// 识别 db 加密状态并（加密时）解出密钥、校验 CURRENT 全文与
    /// 所指 MANIFEST 存在且解密后非空、level.dat 非空——与存档解密
    /// 解密前的校验同口径，坏包在选存档阶段就明确报错。
    static func inspect(dbDir: URL, worldRoot: URL) throws -> Inspection {
        let files = regularFiles(in: dbDir)
        var encryptedNames: [String] = []
        var encryptedSizes: [String: Int64] = [:]
        var currentData: Data? = nil
        for file in files where isMagicCheckedDbFile(name: file.name) {
            let isCurrent = file.name.lowercased() == "current"
            if isCurrent, file.size > Int64(maxCurrentSize) {
                throw CryptoError(
                    message: "db/CURRENT 文件异常过大（超过 64KB），存档可能已损坏，无法可靠处理。")
            }
            let head = try readHead(file.url, count: magic.count)
            if head.count >= oldMagic.count,
               Array(head.prefix(oldMagic.count)) == oldMagic {
                throw CryptoError(
                    message: "检测到旧版加密（AES），这种存档目前无法解密，换一份新版网易存档再试。")
            }
            if isEncryptedHead(head) {
                encryptedNames.append(file.name)
                encryptedSizes[file.name] = file.size
                if isCurrent {
                    currentData = try Data(contentsOf: file.url)
                }
            }
        }
        if encryptedNames.isEmpty {
            return Inspection(encrypted: false, key: nil,
                              encryptedFileNames: [])
        }
        // 加密文件全是空正文（只有魔数头）时不需要真密钥，
        // 任意密钥往返都闭合，不能因 CURRENT 为空报未知密钥。
        let hasNonEmptyPayload = encryptedNames.contains {
            (encryptedSizes[$0] ?? 0) > Int64(magic.count)
        }
        guard levelDatSize(worldRoot: worldRoot) > 0 else {
            throw CryptoError(
                message: "压缩包里没有找到完整的 level.dat，这不是一个完整的世界存档。")
        }
        if !hasNonEmptyPayload {
            return Inspection(encrypted: true, key: defaultKey,
                              encryptedFileNames: encryptedNames)
        }
        let key = try resolveKey(currentData: currentData)
        guard let currentData else {
            throw CryptoError(
                message: "无法识别这个存档的加密密钥，可能不是网易版存档，或格式已更新。")
        }
        let plainCurrent = xor(currentData.dropFirst(magic.count), key: key)
        guard let manifestName = validatedManifestName(fromCurrent: plainCurrent)
        else {
            throw CryptoError(
                message: "db/CURRENT 指向的 MANIFEST 不存在或内容不合法，存档可能已损坏，无法可靠处理。")
        }
        let manifest = files.first {
            $0.name.lowercased() == manifestName.lowercased()
        }
        let manifestEffectiveSize = (manifest?.size ?? 0)
            - (manifest.map { encryptedNames.contains($0.name) } == true
               ? Int64(magic.count) : 0)
        guard manifest != nil, manifestEffectiveSize > 0 else {
            throw CryptoError(
                message: "db/CURRENT 指向的 MANIFEST 不存在或内容不合法，存档可能已损坏，无法可靠处理。")
        }
        return Inspection(encrypted: true, key: key,
                          encryptedFileNames: encryptedNames)
    }

    /// 导出网易加密版前的明文校验（与存档解密加密前同口径）：
    /// 任一 db 文件已加密/旧版加密都拦截（混合状态再加密会弄废存档），
    /// CURRENT 全文合法、所指 MANIFEST 存在且非空、level.dat 非空。
    static func validatePlainForEncryption(dbDir: URL, worldRoot: URL) throws {
        let files = regularFiles(in: dbDir)
        var encryptableCount = 0
        var currentPlain: Data? = nil
        for file in files {
            if shouldEncryptDbFile(name: file.name) {
                encryptableCount += 1
            }
            guard isMagicCheckedDbFile(name: file.name) else { continue }
            let isCurrent = file.name.lowercased() == "current"
            if isCurrent, file.size > Int64(maxCurrentSize) {
                throw CryptoError(
                    message: "db/CURRENT 文件异常过大（超过 64KB），存档可能已损坏，无法可靠处理。")
            }
            let head = try readHead(file.url, count: magic.count)
            if head.count >= oldMagic.count,
               Array(head.prefix(oldMagic.count)) == oldMagic {
                throw CryptoError(
                    message: "检测到旧版加密（AES），这种存档目前无法解密，换一份新版网易存档再试。")
            }
            if isEncryptedHead(head) {
                throw CryptoError(
                    message: "存档副本里还有加密的 db 文件，无法再加密回网易格式，重新选择原存档再试。")
            }
            if isCurrent {
                currentPlain = try Data(contentsOf: file.url)
            }
        }
        if encryptableCount == 0 {
            throw CryptoError(
                message: "这个存档里没有可加密的 db 数据库文件，无法加密回网易格式。")
        }
        guard let currentPlain,
              let manifestName = validatedManifestName(fromCurrent: currentPlain)
        else {
            throw CryptoError(
                message: "db/CURRENT 指向的 MANIFEST 不存在或内容不合法，存档可能已损坏，无法加密回网易格式。")
        }
        let manifest = files.first {
            $0.name.lowercased() == manifestName.lowercased()
        }
        guard let manifest, manifest.size > 0 else {
            throw CryptoError(
                message: "db/CURRENT 指向的 MANIFEST 不存在或内容不合法，存档可能已损坏，无法加密回网易格式。")
        }
        guard levelDatSize(worldRoot: worldRoot) > 0 else {
            throw CryptoError(
                message: "压缩包里没有找到完整的 level.dat，这不是一个完整的世界存档。")
        }
    }

    // MARK: - 流式变换（分块 XOR，不整文件进内存）

    private enum TransformMode { case decrypt, encrypt }

    private static func transformFile(_ src: URL, to dst: URL,
                                      key: [UInt8],
                                      mode: TransformMode) throws {
        let fm = FileManager.default
        let input = try FileHandle(forReadingFrom: src)
        defer { try? input.close() }
        if mode == .decrypt {
            let head = try input.read(upToCount: magic.count) ?? Data()
            guard isEncryptedHead(head) else {
                throw CryptoError(
                    message: "存档文件加密头对不上，存档可能已损坏，重新选择原存档再试。")
            }
        }
        fm.createFile(atPath: dst.path, contents: nil)
        let output = try FileHandle(forWritingTo: dst)
        defer { try? output.close() }
        if mode == .encrypt {
            try output.write(contentsOf: Data(magic))
        }
        var offset = 0
        while let chunk = try input.read(upToCount: chunkSize),
              !chunk.isEmpty {
            var data = chunk
            data.withUnsafeMutableBytes { buffer in
                guard let base = buffer.bindMemory(to: UInt8.self).baseAddress
                else { return }
                for index in 0..<buffer.count {
                    base[index] ^= key[(offset + index) % key.count]
                }
            }
            offset += data.count
            try output.write(contentsOf: data)
        }
        try? output.synchronize()
    }

    /// 原子替换：同目录临时文件成功后才换名，失败原文件原样保留。
    private static func atomicReplace(target: URL, with tmp: URL) throws {
        let fm = FileManager.default
        if fm.fileExists(atPath: target.path) {
            _ = try fm.replaceItemAt(target, withItemAt: tmp)
        } else {
            try fm.moveItem(at: tmp, to: target)
        }
    }

    /// 把工作副本 db 里的加密文件就地解密（逐文件临时文件 + 原子替换，
    /// 单个文件失败不留半截）。只动解压副本，原存档不修改。
    static func decryptInPlace(dbDir: URL, inspection: Inspection,
                               isCancelled: () -> Bool = { false }) throws {
        guard inspection.encrypted, let key = inspection.key else { return }
        let fm = FileManager.default
        for name in inspection.encryptedFileNames {
            if isCancelled() {
                throw ZipArchive.ZipError(message: "已取消")
            }
            let src = dbDir.appendingPathComponent(name)
            let tmp = dbDir.appendingPathComponent(
                ".解密中-\(UUID().uuidString)")
            do {
                try transformFile(src, to: tmp, key: key, mode: .decrypt)
                try atomicReplace(target: src, with: tmp)
            } catch {
                try? fm.removeItem(at: tmp)
                throw error
            }
        }
    }

    /// 生成单个 db 文件的加密临时副本（打包时顶替明文文件进 zip，
    /// 工作副本保持明文，换格式重新打包不用反复加解密）。
    /// 调用方用完删除返回的临时文件。
    static func encryptedTempCopy(of src: URL, key: [UInt8]) throws -> URL {
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("mapart-encrypt-\(UUID().uuidString).tmp")
        do {
            try transformFile(src, to: tmp, key: key, mode: .encrypt)
        } catch {
            try? FileManager.default.removeItem(at: tmp)
            throw error
        }
        return tmp
    }

    // MARK: - 直接注入（仅应用文件区，备份 + 临时校验 + 原子替换）

    /// 注入目标备份名：海报1.zip.bak（只保留最近一份）。
    static func backupURL(for target: URL) -> URL {
        target.deletingLastPathComponent()
            .appendingPathComponent(target.lastPathComponent + ".bak")
    }

    /// 目标是否在应用文件区（Documents）内：外部文件（系统选择器/
    /// 文件 App 打开的）拿不到可写原路径，只能另外导出。
    static func isInAppFiles(_ url: URL, documents: URL) -> Bool {
        let path = url.resolvingSymlinksInPath().standardizedFileURL.path
        let root = documents.resolvingSymlinksInPath()
            .standardizedFileURL.path
        return path.hasPrefix(root + "/")
    }

    /// 校验一份待注入/待恢复的存档包：能解压、能定位世界根、
    /// db 魔数状态与预期一致（加密包还要密钥可解、CURRENT 合法；
    /// 明文包 CURRENT/MANIFEST/level.dat 合法）。返回是否加密。
    @discardableResult
    static func verifyArchive(_ url: URL,
                              expectEncrypted: Bool? = nil) throws -> Bool {
        let fm = FileManager.default
        let dest = fm.temporaryDirectory.appendingPathComponent(
            "mapart-verify-\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: dest) }
        try ZipArchive.unzip(archive: url, to: dest)
        let (root, _) = try ZipArchive.locateWorldRoot(in: dest)
        let dbDir = root.appendingPathComponent("db", isDirectory: true)
        let inspection = try inspect(dbDir: dbDir, worldRoot: root)
        if let expectEncrypted, inspection.encrypted != expectEncrypted {
            throw CryptoError(
                message: expectEncrypted
                    ? "打包结果不是网易加密格式，已停止写入，原存档没有被修改。"
                    : "打包结果不是解密格式，已停止写入，原存档没有被修改。")
        }
        if !inspection.encrypted {
            try validatePlainForEncryption(dbDir: dbDir, worldRoot: root)
        }
        return inspection.encrypted
    }

    private static func copyVerified(_ src: URL, to tmp: URL) throws {
        let fm = FileManager.default
        try fm.copyItem(at: src, to: tmp)
        let srcSize = (try? src.resourceValues(forKeys: [.fileSizeKey]))?
            .fileSize
        let tmpSize = (try? tmp.resourceValues(forKeys: [.fileSizeKey]))?
            .fileSize
        if let srcSize, tmpSize != srcSize {
            try? fm.removeItem(at: tmp)
            throw CryptoError(
                message: "文件拷贝不完整，已停止写入，原存档没有被修改。")
        }
        if let handle = try? FileHandle(forWritingTo: tmp) {
            try? handle.synchronize()
            try? handle.close()
        }
    }

    /// 直接注入：把打包好的新存档写回应用文件区内的原文件。
    /// 顺序：新包拷到同目录临时文件并校验 → 备份原文件到 .bak
    /// （只留最近一份；校验失败不覆盖旧备份）→ 原子替换。
    /// 任一步失败原文件保持原样；替换失败且目标缺失时用 .bak 恢复。
    /// 返回备份文件 URL。
    @discardableResult
    static func inject(produced: URL, into target: URL,
                       expectEncrypted: Bool) throws -> URL {
        let fm = FileManager.default
        guard produced.standardizedFileURL.path
                != target.standardizedFileURL.path else {
            throw CryptoError(message: "导出文件和原存档是同一个文件，已停止注入。")
        }
        let targetValues = try? target.resourceValues(
            forKeys: [.isRegularFileKey])
        guard targetValues?.isRegularFile == true else {
            throw CryptoError(
                message: "原存档文件不在了（可能被移动或删除），只能另外导出。")
        }
        let dir = target.deletingLastPathComponent()
        let backup = backupURL(for: target)
        // 1) 新包拷到同目录临时文件并校验，校验不过不碰原文件、
        // 也不覆盖旧 .bak
        let injectTmp = dir.appendingPathComponent(
            ".注入中-\(UUID().uuidString)")
        do {
            try copyVerified(produced, to: injectTmp)
            try verifyArchive(injectTmp, expectEncrypted: expectEncrypted)
        } catch {
            try? fm.removeItem(at: injectTmp)
            if let crypto = error as? CryptoError { throw crypto }
            if let zip = error as? ZipArchive.ZipError {
                throw CryptoError(
                    message: "新存档校验没通过（\(zip.message)），已停止注入，原存档没有被修改。")
            }
            throw CryptoError(
                message: "新存档校验没通过，已停止注入，原存档没有被修改。")
        }
        // 2) 备份原文件（临时拷贝校验后原子换名，只保留最近一份 .bak）
        let backupTmp = dir.appendingPathComponent(
            ".备份中-\(UUID().uuidString)")
        do {
            try copyVerified(target, to: backupTmp)
            try atomicReplace(target: backup, with: backupTmp)
        } catch {
            try? fm.removeItem(at: backupTmp)
            try? fm.removeItem(at: injectTmp)
            throw CryptoError(
                message: "注入前备份原存档失败，已停止注入，原存档没有被修改。")
        }
        // 3) 原子替换；失败且目标缺失时用 .bak 恢复
        do {
            try atomicReplace(target: target, with: injectTmp)
        } catch {
            try? fm.removeItem(at: injectTmp)
            if !fm.fileExists(atPath: target.path) {
                let restoreTmp = dir.appendingPathComponent(
                    ".恢复中-\(UUID().uuidString)")
                if (try? copyVerified(backup, to: restoreTmp)) != nil {
                    try? atomicReplace(target: target, with: restoreTmp)
                }
                try? fm.removeItem(at: restoreTmp)
            }
            throw CryptoError(
                message: "注入写入失败，原存档已尽量保持原样，备份在「\(backup.lastPathComponent)」，可用「恢复备份」还原。")
        }
        return backup
    }

    /// 恢复备份：把 .bak 校验后原子写回原文件（.bak 本身保留，
    /// 还能再次恢复）。校验不过不碰原文件。
    static func restoreBackup(for target: URL) throws {
        let fm = FileManager.default
        let backup = backupURL(for: target)
        guard fm.fileExists(atPath: backup.path) else {
            throw CryptoError(message: "没有找到备份文件「\(backup.lastPathComponent)」。")
        }
        let dir = target.deletingLastPathComponent()
        let tmp = dir.appendingPathComponent(".恢复中-\(UUID().uuidString)")
        do {
            try copyVerified(backup, to: tmp)
            try verifyArchive(tmp)
            try atomicReplace(target: target, with: tmp)
        } catch {
            try? fm.removeItem(at: tmp)
            if let crypto = error as? CryptoError { throw crypto }
            if let zip = error as? ZipArchive.ZipError {
                throw CryptoError(
                    message: "备份校验没通过（\(zip.message)），没有恢复，原文件没有被修改。")
            }
            throw CryptoError(
                message: "恢复备份失败，原文件没有被修改。")
        }
    }
}
