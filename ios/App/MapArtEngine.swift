//
//  MapArtEngine.swift
//  地图画导入引擎（纯 Swift 逻辑，无 UI 依赖）
//
//  安卓版 MapArtEngine.java（1756 行）的忠实移植：API、中文报错文案、
//  写入顺序、格式常量与 Java 版逐项对应。差异只在平台原语：
//
//  - 压缩：Java 版是 Deflater(9, nowrap=true)，即原始 DEFLATE
//    （RFC 1951，无 zlib 头、无 Adler32 尾），SSTable 块类型字节为 4。
//    Apple Compression 框架的 COMPRESSION_ZLIB 同样是原始 DEFLATE
//    （RFC 1951），名字带 zlib 但不带 RFC 1950 封装，因此直接对接、
//    不需要手动加/去 zlib 头。唯一差别是 Compression 无等级参数
//    （固定约 5 级），Java 版为 9 级：格式相同、解压结果相同，
//    压缩后字节数可能略有出入（增量不保证与安卓逐字节相等）。
//    读取非 0/4 类型块时 Java 版按 zlib 封装（Inflater nowrap=false）
//    解压；本移植手动剥 2 字节 zlib 头与 4 字节 Adler32 尾、校验
//    Adler32 后再走原始 DEFLATE 解压，口径一致。
//  - SHA-256：Apple 平台用 CryptoKit；无 CryptoKit 时（如 Linux）
//    用文件末尾自带的纯 Swift 实现（条件编译）。
//  - 无 Compression 框架时（如 Linux）用文件末尾自带的纯 Swift
//    inflate 解压；压缩退化为 stored-block 原始 DEFLATE（合法格式，
//    但体积大，写表时会因阈值判定改存未压缩块，功能正确、增量变大）。
//    iOS 上始终走 Compression，不受影响。
//  - 随机 mapId：SystemRandomNumberGenerator 取满 64 位，
//    与 Java SecureRandom.nextLong() 分布一致。
//  - CRC32C：查表自实现（多项式 0x82F63B78），与 Java 版一致。
//
//  写入方式：新增一张压缩 SSTable（level 0，含新地图记录 + 结构模板
//  记录）+ 向 MANIFEST 追加一条 VersionEdit。先写表并自校验（回读
//  CRC、像素、模板字段），校验通过后才追加 MANIFEST；失败/取消删除
//  新表、MANIFEST 截回原长度，不留半成品。背包预置开启时同一张表
//  多一条 patch 后的 ~local_player 记录（移植自 MC 音乐工坊 iOS
//  MusicExporter.swift，见 InventoryPreset 处说明）。
//
//  格式依据：幻想市存档实测 + prototype_inject.py /
//  prototype_structure.py / prototype_structure_backed.py 原型
//  （2026-12-20 跑通），与安卓版相同。
//
//  要求 iOS 13.4+（FileHandle 抛错式读写 API）。
//

import Foundation
#if canImport(Compression)
import Compression
#endif
#if canImport(CryptoKit)
import CryptoKit
#endif

/// 进度回调与取消查询（对应 Java 版 MapArtEngine.Progress 接口）。
/// stage 为中文阶段名（"扫描存档" / "写入地图画" / "校验写入结果"），
/// total 为 -1 表示总数未知（扫描阶段）。
public protocol MapArtProgress {
    func onProgress(stage: String, done: Int64, total: Int64)
    func isCancelled() -> Bool
}

public enum MapArtEngine {

    public enum Backing {
        case none
        case smoothStone
        case quartz
    }

    /// 背包预置方块：导入时把隐藏方块替换塞进玩家背包指定格。
    /// 默认关闭；关闭时写入条目与加此功能前完全一致。
    /// 移植自 MC 音乐工坊 iOS `MusicExporter.swift` 的
    /// `InventoryPreset` / `hiddenBlocks`（同仓已验证实现），
    /// 差异：地图画版不合成默认玩家——存档没有玩家记录、
    /// 最新记录是删除标记或玩家 NBT 解析失败时跳过预置，
    /// 导入照常完成，结果在 `Result.inventoryPreset` 明示。
    public struct InventoryPreset {
        public var enabled: Bool
        public var blockId: String
        /// 背包格 0...35（0...8 快捷栏，9...35 背包），越界时夹回。
        public var slot: Int
        /// 数量 1...64，越界时夹回。
        public var count: Int
        /// 结构方块预填的结构名；空则用本次模板名。
        public var structureName: String

        public init(enabled: Bool = false,
                    blockId: String = "minecraft:structure_block",
                    slot: Int = 0, count: Int = 1,
                    structureName: String = "") {
            self.enabled = enabled
            self.blockId = blockId
            self.slot = slot
            self.count = count
            self.structureName = structureName
        }

        public struct HiddenBlock {
            public var id: String
            public var label: String
            /// 格子选中时显示的一字简称。
            public var shortLabel: String
        }

        /// 隐藏方块清单（id + 中文名），与工坊一致。
        public static let hiddenBlocks: [HiddenBlock] = [
            HiddenBlock(id: "minecraft:structure_block",
                        label: "结构方块", shortLabel: "结"),
            HiddenBlock(id: "minecraft:command_block",
                        label: "命令方块", shortLabel: "命"),
            HiddenBlock(id: "minecraft:chain_command_block",
                        label: "连锁命令方块", shortLabel: "连"),
            HiddenBlock(id: "minecraft:repeating_command_block",
                        label: "循环命令方块", shortLabel: "循"),
            HiddenBlock(id: "minecraft:barrier",
                        label: "屏障", shortLabel: "屏"),
            HiddenBlock(id: "minecraft:light_block",
                        label: "光源方块", shortLabel: "光"),
            HiddenBlock(id: "minecraft:structure_void",
                        label: "结构空位", shortLabel: "空"),
            HiddenBlock(id: "minecraft:deny",
                        label: "拒绝方块", shortLabel: "拒"),
            HiddenBlock(id: "minecraft:allow",
                        label: "允许方块", shortLabel: "允"),
            HiddenBlock(id: "minecraft:border_block",
                        label: "边界方块", shortLabel: "界"),
        ]

        public static func label(for blockId: String) -> String {
            hiddenBlocks.first { $0.id == blockId }?.label ?? blockId
        }

        public static func shortLabel(for blockId: String) -> String {
            hiddenBlocks.first { $0.id == blockId }?.shortLabel ?? "?"
        }

        /// 格子的人话描述：快捷栏第 1 格（格 0）/ 背包第 1 格（格 9）。
        public static func slotLabel(_ slot: Int) -> String {
            let clamped = min(35, max(0, slot))
            if clamped < 9 {
                return "快捷栏第 \(clamped + 1) 格（格 \(clamped)）"
            }
            return "背包第 \(clamped - 8) 格（格 \(clamped)）"
        }
    }

    /// 背包预置结果报告：未开启 / 已写入 / 已跳过（带原因）。
    public struct InventoryPresetReport {
        public var enabled: Bool
        public var applied: Bool
        public var blockId: String
        public var blockLabel: String
        /// 实际使用的格子（已夹回 0...35）。
        public var slot: Int
        /// 实际使用的数量（已夹回 1...64）。
        public var count: Int
        /// 结构方块实际预填的结构名；非结构方块或未开启为 nil。
        public var structureName: String?
        /// 跳过原因；已写入或未开启为 nil。
        public var skippedReason: String?

        /// 完成页一行文案。
        public var summary: String {
            if !enabled { return "未开启" }
            if applied {
                var text = blockLabel + " ×\(count) → "
                    + InventoryPreset.slotLabel(slot)
                if let structureName = structureName {
                    text += " · 结构名 " + structureName
                }
                return text
            }
            return "已跳过：" + (skippedReason ?? "未知原因")
        }
    }

    public struct Options {
        public var width: Int
        public var height: Int
        /// 量化档位：8（原图）/ 5 / 4。
        public var quantBits: Int
        public var templateName: String
        public var artName: String?
        /// nil 时按默认带平滑石头背板处理（与 Java 版一致）。
        public var backing: Backing?
        /// 背包预置方块（默认关）。
        public var inventoryPreset: InventoryPreset

        public init(width: Int, height: Int, quantBits: Int = 5,
                    templateName: String, artName: String? = nil,
                    backing: Backing? = nil,
                    inventoryPreset: InventoryPreset = InventoryPreset()) {
            self.width = width
            self.height = height
            self.quantBits = quantBits
            self.templateName = templateName
            self.artName = artName
            self.backing = backing
            self.inventoryPreset = inventoryPreset
        }
    }

    public typealias Progress = MapArtProgress

    public struct Result {
        /// db 目录体积增量（新表 + MANIFEST 追加，含 padding）。
        public var dbDeltaBytes: Int64
        /// 新建地图记录条数（去重/复用后）。
        public var newMapCount: Int
        /// 未新建记录的格子数（块内去重 + 复用存档已有地图）；
        /// newMapCount + reusedMapCount == width * height。
        public var reusedMapCount: Int
        public var templateName: String
        /// 背包预置结果（未开启时 enabled=false）。
        public var inventoryPreset: InventoryPresetReport
    }

    public struct EngineException: Error, CustomStringConvertible, LocalizedError {
        public var message: String
        public init(_ message: String) { self.message = message }
        public var description: String { message }
        public var errorDescription: String? { message }
    }

    /// 扫描 db 目录：已有模板名集合、地图数。供 UI 撞名检查。
    public struct DbInfo {
        public var templateNames: Set<String>
        /// 现存 map_ 记录数（按 mapId 去重，删除墓碑不计）。
        public var mapCount: Int
        /// 扫描到的记录条数（.ldb 内部条目 + .log WriteBatch 条目）。
        public var recordCount: Int64
    }

    // ================= 公开 API =================

    public static func scanDb(dbDir: URL, progress: (any Progress)?) throws -> DbInfo {
        let s = try scan(dbDir: dbDir, progress: progress, full: false)
        return DbInfo(templateNames: s.presentTemplates(),
                      mapCount: s.presentMaps.count,
                      recordCount: s.recordCount)
    }

    /// tiles: width*height 个 [UInt8]（每块 65536 字节 RGBA，行优先
    /// 左上起，未量化；引擎内 alpha 压平 255 + 按 quantBits 量化：
    /// 8=不量化，5=&0xF8，4=&0xF0）。写入 dbDir（调用方保证是副本目录）。
    public static func importTiles(dbDir: URL, tiles: [[UInt8]],
                                   options o: Options,
                                   progress p: (any Progress)?) throws -> Result {
        try validateImport(dbDir: dbDir, tiles: tiles, options: o)
        let backing = o.backing ?? .smoothStone
        // 模板名规范化：去首尾空白、命名空间转小写（游戏按小写命名空间找模板，
        // 键里写大写命名空间会查不到）。撞名检查、写入键、Result 全用规范化名，
        // 不能只靠 UI 规范化——引擎直调时同样成立（照安卓版）。
        let templateName = normalizeTemplateName(o.templateName)
        let artName: String
        if let a = o.artName, !javaTrim(a).isEmpty {
            artName = javaTrim(a)
        } else {
            artName = stripNamespace(templateName)
        }
        try checkCancelled(p)

        // 量化 + 块内去重（SHA-256）
        var quantized: [[UInt8]] = []
        quantized.reserveCapacity(tiles.count)
        for t in tiles { quantized.append(quantize(t, quantBits: o.quantBits)) }
        var hashToUnique: [String: Int] = [:]
        var uniqueTiles: [[UInt8]] = []
        var uniqueHashes: [String] = []
        var tileUniqueIdx = [Int](repeating: 0, count: quantized.count)
        for i in 0..<quantized.count {
            let h = sha256Hex(quantized[i], offset: 0, length: quantized[i].count)
            if let idx = hashToUnique[h] {
                tileUniqueIdx[i] = idx
            } else {
                let idx = uniqueTiles.count
                hashToUnique[h] = idx
                uniqueTiles.append(quantized[i])
                uniqueHashes.append(h)
                tileUniqueIdx[i] = idx
            }
        }

        // 全量扫描：模板名 / 已有 mapId 与 map_uuid 引用 / 中心 / 已有地图颜色哈希 / seq；
        // 背包预置开启时顺带按 seq 追 ~local_player 最新记录（表 + .log）
        let s = try scan(dbDir: dbDir, progress: p, full: true,
                         trackPlayer: o.inventoryPreset.enabled)
        // 撞名按规范化名比：存档里已有 MapArt:x 时再导 mapart:x 是同一个模板。
        for existing in s.presentTemplates()
        where normalizeTemplateName(existing) == templateName {
            throw MapArtEngine.EngineException("模板名已存在：" + templateName + "，请换一个名字")
        }
        try checkCancelled(p)

        // 分配 mapId：优先复用存档已有相同画面（mapLocked=1 且 scale=0），否则随机新 ID
        var uniqueMapIds = [Int64](repeating: 0, count: uniqueTiles.count)
        var needNew: [Int] = []
        for u in 0..<uniqueTiles.count {
            if let existing = s.reusableMapId(colorHash: uniqueHashes[u]) {
                uniqueMapIds[u] = existing
            } else {
                needNew.append(u)
            }
        }
        var usedIds = s.mapIds
        usedIds.formUnion(s.referencedIds)
        var rng = SystemRandomNumberGenerator()
        for u in needNew {
            var id: Int64
            repeat {
                id = Int64(bitPattern: rng.next())
            } while id == 0 || id == -1 || usedIds.contains(id)
            usedIds.insert(id)
            uniqueMapIds[u] = id
        }
        // 格子级复用计数：新建记录数 = needNew.count，其余格子都算复用
        let reusedCells = tiles.count - needNew.count

        // 中心坐标：%128==0，避开已有中心，从 (200064,200064) 起按 128 步进
        var centers: [Int: (Int32, Int32)] = [:]
        var usedCenters = s.centers
        var cand: Int64 = 0
        for u in needNew {
            var cx: Int32 = 0
            var cz: Int32 = 0
            while true {
                let x = 200064 + 128 * cand
                cand += 1
                if x > Int64(Int32.max) - 128 {
                    throw MapArtEngine.EngineException("找不到可用的地图中心坐标")
                }
                cx = Int32(x)
                cz = 200064
                if usedCenters.insert(packCenter(cx, cz)).inserted { break }
            }
            centers[u] = (cx, cz)
        }

        // 每格 mapId（行优先，左上起）
        var cellMapIds = [Int64](repeating: 0, count: tiles.count)
        for i in 0..<tiles.count { cellMapIds[i] = uniqueMapIds[tileUniqueIdx[i]] }

        // 组装待写条目：新地图记录 + 结构模板
        var entries: [Entry] = []
        for u in needNew {
            let c = centers[u]!
            let value = buildMapRecord(quantizedTile: uniqueTiles[u],
                                       mapId: uniqueMapIds[u],
                                       xCenter: c.0, zCenter: c.1)
            entries.append(Entry(userKey: Array(("map_" + String(uniqueMapIds[u])).utf8),
                                 value: value))
        }
        let templateValue = buildTemplate(width: o.width, height: o.height,
                                          backing: backing,
                                          cellMapIds: cellMapIds,
                                          artName: artName)
        let templateKey = Array(("structuretemplate_" + templateName).utf8)
        entries.append(Entry(userKey: templateKey, value: templateValue))
        // 背包预置：patch 最新玩家记录（无玩家/删除标记/解析失败则跳过，
        // 报告带原因，导入照常；不合成默认玩家）。patch 记录进同一张
        // 新 SSTable，seq 顺延；条目按 userKey 排序即 internal key
        // 排序（userKey 互不相同，seq/type 不参与比较）。
        let preset = prepareInventoryPreset(scan: s, options: o,
                                            templateName: templateName,
                                            backing: backing)
        if let playerValue = preset.playerValue {
            entries.append(Entry(userKey: localPlayerKey, value: playerValue))
        }
        entries.sort { compareUnsigned($0.userKey, $1.userKey) < 0 }

        let seq0 = s.maxSeq + 1
        if seq0 < 1 || seq0 + Int64(entries.count) >= (Int64(1) << 56) {
            throw MapArtEngine.EngineException("存档序列号异常，无法安全写入")
        }
        var newFileNum = max(s.manifest.nextFile, s.maxExistingFileNum + 1)
        var tableFile: URL
        while true {
            tableFile = dbDir.appendingPathComponent(
                String(format: "%06lld.ldb", newFileNum))
            if !FileManager.default.fileExists(atPath: tableFile.path) { break }
            newFileNum += 1
        }

        try checkCancelled(p)
        progress(p, stage: "写入地图画", done: 0, total: Int64(entries.count))
        let manifestSizeBefore = fileSize(of: s.manifest.file)
        var manifestAppended = false
        do {
            let writer = try TableWriter(file: tableFile)
            let tableSize: Int64
            do {
                for i in 0..<entries.count {
                    try checkCancelled(p)
                    let e = entries[i]
                    e.ikey = internalKey(userKey: e.userKey, seq: seq0 + Int64(i), type: 1)
                    try writer.add(ikey: e.ikey, value: e.value)
                    progress(p, stage: "写入地图画",
                             done: Int64(i + 1), total: Int64(entries.count))
                }
                tableSize = try writer.finish()
            } catch {
                writer.abort()
                throw error
            }

            // 自校验：回读新表 CRC、条目逐字节、像素、模板关键字段
            progress(p, stage: "校验写入结果", done: 0, total: 1)
            try verifyNewTable(tableFile: tableFile, entries: entries, options: o,
                               templateName: templateName,
                               backing: backing, cellMapIds: cellMapIds,
                               artName: artName, uniqueTiles: uniqueTiles,
                               needNew: needNew, uniqueMapIds: uniqueMapIds)
            try checkCancelled(p)

            // 追加 MANIFEST VersionEdit
            let edit = buildVersionEdit(nextFile: newFileNum + 1,
                                        lastSequence: seq0 + Int64(entries.count) - 1,
                                        fileNum: newFileNum,
                                        fileSize: tableSize,
                                        smallest: writer.smallest ?? [],
                                        largest: writer.largest ?? [])
            let appended = try appendLogRecord(file: s.manifest.file, payload: edit)
            manifestAppended = true
            progress(p, stage: "校验写入结果", done: 1, total: 1)

            return Result(dbDeltaBytes: tableSize + appended,
                          newMapCount: needNew.count,
                          reusedMapCount: reusedCells,
                          templateName: templateName,
                          inventoryPreset: preset.report)
        } catch {
            if !manifestAppended {
                // 回滚：删新表，MANIFEST 若被部分追加则截回原长度
                if fileSize(of: s.manifest.file) != manifestSizeBefore {
                    truncateFile(s.manifest.file, to: manifestSizeBefore)
                }
                if FileManager.default.fileExists(atPath: tableFile.path) {
                    try? FileManager.default.removeItem(at: tableFile)
                    if FileManager.default.fileExists(atPath: tableFile.path) {
                        // 删除失败时在错误信息里说明，避免留下无主表文件却无人知晓
                        throw MapArtEngine.EngineException(errorMessage(error)
                            + "（且新表文件 " + tableFile.lastPathComponent
                            + " 删除失败，请手动删除）")
                    }
                }
            }
            throw error
        }
    }

    /// 预计增量估算：量化去重后 tile 逐块 deflate 求和 + 模板估算 +
    /// MANIFEST 估算。纯计算不写盘。
    public static func estimateDelta(tiles: [[UInt8]], options o: Options?) -> Int64 {
        guard let o = o, !tiles.isEmpty else { return 0 }
        let bits = (o.quantBits == 4 || o.quantBits == 5) ? o.quantBits : 8
        var seen = Set<String>()
        var sum: Int64 = 0
        for t in tiles {
            if t.count != 65536 { continue }
            let q = quantize(t, quantBits: bits)
            if seen.insert(sha256Hex(q, offset: 0, length: q.count)).inserted {
                sum += Int64(deflateLength(q)) + 80 // 记录键/索引等开销
            }
        }
        let templateEst: Int64
        if o.width >= 1 && o.height >= 1 && o.width * o.height == tiles.count {
            var dummy = [Int64](repeating: 0, count: tiles.count)
            for i in 0..<dummy.count { dummy[i] = 1000000 + Int64(i) }
            let backing = o.backing ?? .smoothStone
            let art: String
            if let a = o.artName, !javaTrim(a).isEmpty {
                art = javaTrim(a)
            } else {
                art = stripNamespace(normalizeTemplateName(o.templateName))
            }
            let tpl = buildTemplate(width: o.width, height: o.height,
                                    backing: backing, cellMapIds: dummy,
                                    artName: art)
            templateEst = Int64(deflateLength(tpl)) + 120
        } else {
            templateEst = 200 + Int64(tiles.count) * 60
        }
        // 背包预置开启时新表多一条 patch 后的玩家记录：原玩家 NBT
        // 大小未知（纯计算不扫盘），按压缩后约 4KB 粗估。
        let presetEst: Int64 = o.inventoryPreset.enabled ? 4096 : 0
        return sum + templateEst + presetEst + 160 // MANIFEST 追加估算
    }

    // ================= 校验与小工具 =================

    // 注：Java 版此处另有「导入参数为空」（Options 为 null）；
    // Swift 版 Options 非可选，该情形由类型系统排除。
    private static func validateImport(dbDir: URL, tiles: [[UInt8]],
                                       options o: Options) throws {
        if !isDirectory(dbDir) {
            throw MapArtEngine.EngineException("存档 db 目录不存在：" + dbDir.path)
        }
        if o.width < 1 || o.height < 1 {
            throw MapArtEngine.EngineException("拼图尺寸不合法")
        }
        if o.quantBits != 8 && o.quantBits != 5 && o.quantBits != 4 {
            throw MapArtEngine.EngineException("量化档位只支持 8/5/4 bit（实际 \(o.quantBits)）")
        }
        if javaTrim(o.templateName).isEmpty {
            throw MapArtEngine.EngineException("模板名不能为空")
        }
        // 模板名基本校验（与 UI 同口径的下限版，不限长度——超长名引擎能写）：
        // 无命名空间/带空格的键写进存档游戏也查不到，不能默默写废模板。
        let tpl = normalizeTemplateName(o.templateName)
        let colonCount = tpl.filter { $0 == ":" }.count
        guard colonCount == 1, let colon = tpl.firstIndex(of: ":"),
              colon != tpl.startIndex,
              tpl.index(after: colon) != tpl.endIndex else {
            throw MapArtEngine.EngineException("模板名要带命名空间，如 mapart:海报1")
        }
        let namespace = tpl[..<colon]
        let tplName = tpl[tpl.index(after: colon)...]
        if !namespace.allSatisfy({ $0.isASCII && ($0.isLowercase || $0.isNumber
            || $0 == "_" || $0 == "." || $0 == "-") }) {
            throw MapArtEngine.EngineException("模板名冒号前只能用字母、数字和 _ . -")
        }
        if tplName.contains(where: { $0.isWhitespace || $0 == "\\" })
            || tplName.unicodeScalars.contains(where: { $0.value < 0x20 || $0.value == 0x7F }) {
            throw MapArtEngine.EngineException("模板名不能有空格和反斜杠")
        }
        if tplName.hasPrefix("/") || tplName.hasSuffix("/") || tplName.contains("//") {
            throw MapArtEngine.EngineException("模板名里的斜杠位置不对")
        }
        // 地图画名进 NBT 字符串（2 字节长度前缀，逐格带 " 行-列" 后缀）：
        // 超长会把长度截断写坏 NBT，必须在写盘前拦下。
        let effectiveArt: String
        if let a = o.artName, !javaTrim(a).isEmpty {
            effectiveArt = javaTrim(a)
        } else {
            effectiveArt = stripNamespace(tpl)
        }
        if effectiveArt.utf8.count > 65520 {
            throw MapArtEngine.EngineException("地图画名称太长了")
        }
        if Int64(tiles.count) != Int64(o.width) * Int64(o.height) {
            throw MapArtEngine.EngineException("图块数量与拼图尺寸不一致")
        }
        for t in tiles {
            if t.count != 65536 {
                throw MapArtEngine.EngineException("图块数据不完整（每块须为 128×128 RGBA）")
            }
        }
    }

    /// 模板名规范化：去首尾空白、命名空间转小写（名字部分大小写保留）。
    private static func normalizeTemplateName(_ raw: String) -> String {
        let t = javaTrim(raw)
        guard let colon = t.firstIndex(of: ":") else { return t }
        return t[..<colon].lowercased() + String(t[colon...])
    }

    private static func stripNamespace(_ templateName: String) -> String {
        if let i = templateName.firstIndex(of: ":") {
            let rest = templateName[templateName.index(after: i)...]
            if !rest.isEmpty { return String(rest) }
        }
        return templateName
    }

    /// Java String.trim() 语义：去掉首尾 <= U+0020 的字符。
    private static func javaTrim(_ s: String) -> String {
        var scalars = Array(s.unicodeScalars)
        while let f = scalars.first, f.value <= 0x20 { scalars.removeFirst() }
        while let l = scalars.last, l.value <= 0x20 { scalars.removeLast() }
        var out = ""
        out.unicodeScalars.append(contentsOf: scalars)
        return out
    }

    private static func checkCancelled(_ p: (any Progress)?) throws {
        if let p = p, p.isCancelled() {
            throw MapArtEngine.EngineException("已取消")
        }
    }

    private static func progress(_ p: (any Progress)?, stage: String,
                                 done: Int64, total: Int64) {
        p?.onProgress(stage: stage, done: done, total: total)
    }

    private static func errorMessage(_ error: Error) -> String {
        if let e = error as? MapArtEngine.EngineException { return e.message }
        return (error as NSError).localizedDescription
    }

    private static func quantize(_ tile: [UInt8], quantBits: Int) -> [UInt8] {
        let mask: UInt8 = quantBits == 5 ? 0xF8 : quantBits == 4 ? 0xF0 : 0xFF
        var out = [UInt8](repeating: 0, count: tile.count)
        var i = 0
        while i < tile.count {
            out[i] = tile[i] & mask
            out[i + 1] = tile[i + 1] & mask
            out[i + 2] = tile[i + 2] & mask
            out[i + 3] = 255
            i += 4
        }
        return out
    }

    private static func sha256Hex(_ data: [UInt8], offset: Int, length: Int) -> String {
        let digest = sha256(Array(data[offset..<(offset + length)]))
        let hexDigits: [Character] = Array("0123456789abcdef")
        var out = ""
        out.reserveCapacity(64)
        for b in digest {
            out.append(hexDigits[Int(b >> 4)])
            out.append(hexDigits[Int(b & 0x0F)])
        }
        return out
    }

    private static func sha256(_ data: [UInt8]) -> [UInt8] {
        #if canImport(CryptoKit)
        return Array(SHA256.hash(data: Data(data)))
        #else
        return sha256Pure(data)
        #endif
    }

    private static func deflateLength(_ data: [UInt8]) -> Int {
        deflateRaw(data).count
    }

    /// 原始 DEFLATE（RFC 1951，无 zlib 封装），对应 Java
    /// Deflater(9, nowrap=true)。Compression 的 COMPRESSION_ZLIB
    /// 同为原始 DEFLATE，可直接对接；等级固定约 5 级。
    private static func deflateRaw(_ data: [UInt8]) -> [UInt8] {
        if data.isEmpty { return [0x03, 0x00] }
        #if canImport(Compression)
        let capacity = data.count + data.count / 16 + 64
        var dst = [UInt8](repeating: 0, count: capacity)
        let written = dst.withUnsafeMutableBufferPointer { dstBuf in
            data.withUnsafeBufferPointer { srcBuf in
                compression_encode_buffer(dstBuf.baseAddress!, capacity,
                                          srcBuf.baseAddress!, data.count,
                                          nil, COMPRESSION_ZLIB)
            }
        }
        if written > 0 {
            return Array(dst[0..<written])
        }
        // 编码失败时退化为 stored-block（合法原始 DEFLATE）；
        // 写表阈值判定会改存未压缩块，不影响正确性。
        return deflateStored(data)
        #else
        return deflateStored(data)
        #endif
    }

    /// 原始 DEFLATE 解压，对应 Java Inflater(nowrap=true)；
    /// nowrap=false 时按 zlib 封装（RFC 1950）剥头尾并校验 Adler32，
    /// 对应 Java Inflater(nowrap=false)。
    /// 与 Java 版的一处口径差别：截断/需字典等损坏输入 Java 版会
    /// 静默返回已解出的部分，本移植一律抛「表文件解压失败」。
    private static func inflate(_ raw: [UInt8], nowrap: Bool,
                                fileName: String) throws -> [UInt8] {
        var payload = raw
        var expectedAdler: UInt32? = nil
        if !nowrap {
            // zlib 头：CMF/FLG，CM=8，(CMF<<8|FLG) % 31 == 0；
            // FDICT 置位时带 4 字节字典 ID（本引擎不支持字典）。
            guard raw.count >= 6 else {
                throw MapArtEngine.EngineException("表文件解压失败：" + fileName)
            }
            let cmf = Int(raw[0])
            let flg = Int(raw[1])
            guard cmf & 0x0F == 8, cmf >> 4 <= 7,
                  ((cmf << 8) | flg) % 31 == 0, flg & 0x20 == 0 else {
                throw MapArtEngine.EngineException("表文件解压失败：" + fileName)
            }
            let n = raw.count
            expectedAdler = (UInt32(raw[n - 4]) << 24)
                | (UInt32(raw[n - 3]) << 16)
                | (UInt32(raw[n - 2]) << 8)
                | UInt32(raw[n - 1])
            payload = Array(raw[2..<(n - 4)])
        }
        let out = try inflateRaw(payload, fileName: fileName)
        if let expected = expectedAdler, adler32(out) != expected {
            throw MapArtEngine.EngineException("表文件解压失败：" + fileName)
        }
        return out
    }

    private static func inflateRaw(_ raw: [UInt8], fileName: String) throws -> [UInt8] {
        if raw.isEmpty {
            throw MapArtEngine.EngineException("表文件解压失败：" + fileName)
        }
        #if canImport(Compression)
        // 输出大小未知：容量翻倍重试，直到写不满为止。
        // 解压后上限 128MB（照安卓）：损坏/膨胀块不能把内存吃光。
        let capLimit = 128 * 1024 * 1024
        var capacity = min(max(raw.count * 3 + 64, 65536), capLimit)
        while true {
            var dst = [UInt8](repeating: 0, count: capacity)
            let written = dst.withUnsafeMutableBufferPointer { dstBuf in
                raw.withUnsafeBufferPointer { srcBuf in
                    compression_decode_buffer(dstBuf.baseAddress!, capacity,
                                              srcBuf.baseAddress!, raw.count,
                                              nil, COMPRESSION_ZLIB)
                }
            }
            if written == 0 {
                throw MapArtEngine.EngineException("表文件解压失败：" + fileName)
            }
            if written < capacity {
                return Array(dst[0..<written])
            }
            if capacity >= capLimit {
                throw MapArtEngine.EngineException("表文件块解压后过大：" + fileName)
            }
            capacity = min(capacity * 2, capLimit)
        }
        #else
        let pure = try inflatePure(raw, fileName: fileName)
        if pure.count > 128 * 1024 * 1024 {
            throw MapArtEngine.EngineException("表文件块解压后过大：" + fileName)
        }
        return pure
        #endif
    }

    private static func adler32(_ data: [UInt8]) -> UInt32 {
        var a: UInt32 = 1
        var b: UInt32 = 0
        for byte in data {
            a = (a + UInt32(byte)) % 65521
            b = (b + a) % 65521
        }
        return (b << 16) | a
    }

    private static func compareUnsigned(_ a: [UInt8], _ b: [UInt8]) -> Int {
        let n = min(a.count, b.count)
        for i in 0..<n {
            if a[i] != b[i] { return Int(a[i]) - Int(b[i]) }
        }
        return a.count - b.count
    }

    private static func packCenter(_ x: Int32, _ z: Int32) -> Int64 {
        (Int64(x) << 32) | Int64(UInt32(bitPattern: z))
    }

    private final class Entry {
        let userKey: [UInt8]
        let value: [UInt8]
        var ikey: [UInt8] = []
        init(userKey: [UInt8], value: [UInt8]) {
            self.userKey = userKey
            self.value = value
        }
    }

    // ================= 文件小工具 =================

    private static func isDirectory(_ url: URL) -> Bool {
        let attrs = try? FileManager.default.attributesOfItem(atPath: url.path)
        return (attrs?[.type] as? FileAttributeType) == .typeDirectory
    }

    private static func isRegularFile(_ url: URL) -> Bool {
        let attrs = try? FileManager.default.attributesOfItem(atPath: url.path)
        return (attrs?[.type] as? FileAttributeType) == .typeRegular
    }

    private static func fileSize(of url: URL) -> Int64 {
        let attrs = try? FileManager.default.attributesOfItem(atPath: url.path)
        return (attrs?[.size] as? NSNumber)?.int64Value ?? -1
    }

    private static func readWholeFile(_ url: URL) throws -> [UInt8] {
        // MANIFEST/.log 整文件读入：损坏存档里的巨型日志不能把内存吃光。
        if fileSize(of: url) > 512 * 1024 * 1024 {
            throw MapArtEngine.EngineException("存档文件过大：" + url.lastPathComponent)
        }
        do {
            return Array(try Data(contentsOf: url))
        } catch {
            throw MapArtEngine.EngineException("无法读取文件：" + url.lastPathComponent
                + "（" + (error as NSError).localizedDescription + "）")
        }
    }

    /// 回滚截断（尽力而为，失败不掩盖原始错误，与 Java 版一致）。
    private static func truncateFile(_ url: URL, to length: Int64) {
        guard let handle = FileHandle(forWritingAtPath: url.path) else { return }
        do {
            try handle.truncate(atOffset: UInt64(length))
            try handle.synchronize()
            try handle.close()
        } catch {
            try? handle.close()
        }
    }

    // ================= 扫描 =================

    private static let mapPrefix = Array("map_".utf8)
    private static let templatePrefix = Array("structuretemplate_".utf8)
    // NBT long 标签 "map_uuid"：04 08 00 'map_uuid' + 8 字节小端值
    private static let mapUuidPattern: [UInt8] =
        [4, 8, 0, 0x6D, 0x61, 0x70, 0x5F, 0x75, 0x75, 0x69, 0x64] // m a p _ u u i d

    private final class ManifestInfo {
        var file: URL
        var nextFile: Int64 = 0
        var lastSequence: Int64 = 0
        var logNumber: Int64 = 0
        var prevLogNumber: Int64 = 0
        // MANIFEST 中 new_file 加入、deleted_file 移除后的存活表编号集。
        // 不在集内的 .ldb 是孤儿表（崩溃残留/已淘汰未删），游戏打开
        // 存档时会忽略并删除，扫描必须同样忽略，否则会假撞名、还会
        // 复用孤儿表里的地图记录，写出引用不存在地图的模板。
        var liveTables = Set<Int64>()
        init(file: URL) { self.file = file }
    }

    private struct TemplateState {
        var seq: Int64 = -1
        var present = false
    }

    private final class Scan {
        let progress: (any Progress)?
        let full: Bool
        /// 背包预置开启时追 ~local_player 最新记录（表 + .log 按 seq）。
        let trackPlayer: Bool
        var recordCount: Int64 = 0
        var maxSeq: Int64 = 0
        /// ~local_player 最新记录：seq / type（1=put，其余视为删除）/ 值。
        /// localPlayerSeq < 0 表示从未出现。
        var localPlayerSeq: Int64 = -1
        var localPlayerType: Int = 0
        var localPlayerValue: [UInt8]? = nil
        var templates: [String: TemplateState] = [:]
        var mapIds = Set<Int64>()            // 所有出现过的 map_ id（含已删）
        var presentMaps = Set<Int64>()
        var mapVersionSeq: [Int64: Int64] = [:]
        var referencedIds = Set<Int64>()      // map_uuid 引用
        var centers = Set<Int64>()            // packCenter
        // 颜色哈希 -> 候选 mapId（保持插入序，对应 Java LinkedHashSet）
        var colorHashToIds: [String: [Int64]] = [:]
        var mapColorHash: [Int64: String] = [:]
        var manifest: ManifestInfo!
        var maxExistingFileNum: Int64 = 0

        init(progress: (any Progress)?, full: Bool,
             trackPlayer: Bool = false) {
            self.progress = progress
            self.full = full
            self.trackPlayer = trackPlayer
        }

        func presentTemplates() -> Set<String> {
            var out = Set<String>()
            for (name, st) in templates where st.present {
                out.insert(name)
            }
            return out
        }

        func reusableMapId(colorHash: String) -> Int64? {
            guard let ids = colorHashToIds[colorHash] else { return nil }
            for id in ids where presentMaps.contains(id) {
                return id
            }
            return nil
        }

        func onEntry(userKey: [UInt8], seq: Int64, type: Int,
                     value: [UInt8]?) throws {
            recordCount += 1
            if seq > maxSeq { maxSeq = seq }
            if (recordCount & 0x1FFF) == 0 {
                try MapArtEngine.checkCancelled(progress)
                MapArtEngine.progress(progress, stage: "扫描存档",
                                      done: recordCount, total: -1)
            }
            let isPut = type == 1
            // 玩家记录按 seq 取最新（表先扫、.log 后扫，同 seq 后到者胜）；
            // 最新是删除标记时 value 清空，预置按无玩家跳过。
            if trackPlayer && userKey == MapArtEngine.localPlayerKey
                && seq >= localPlayerSeq {
                localPlayerSeq = seq
                localPlayerType = type
                localPlayerValue = isPut ? value : nil
            }
            if MapArtEngine.startsWith(userKey, MapArtEngine.templatePrefix) {
                let name = String(decoding: userKey[MapArtEngine.templatePrefix.count...],
                                  as: UTF8.self)
                var st = templates[name] ?? TemplateState()
                if seq >= st.seq {
                    st.seq = seq
                    st.present = isPut
                    templates[name] = st
                }
            } else if MapArtEngine.startsWith(userKey, MapArtEngine.mapPrefix) {
                if let id = MapArtEngine.parseMapId(userKey) {
                    mapIds.insert(id)
                    let known = mapVersionSeq[id] ?? -1
                    if seq >= known {
                        mapVersionSeq[id] = seq
                        if isPut {
                            presentMaps.insert(id)
                            if full, let value = value {
                                indexMapValue(id: id, value: value)
                            }
                        } else {
                            presentMaps.remove(id)
                            removeColorHash(id)
                        }
                    }
                }
            }
            if full && isPut, let value = value {
                scanMapUuidRefs(value)
            }
        }

        private func indexMapValue(id: Int64, value: [UInt8]) {
            guard let f = MapArtEngine.parseMapFields(value) else {
                removeColorHash(id)
                return
            }
            if f.hasCenter {
                centers.insert(MapArtEngine.packCenter(f.xCenter, f.zCenter))
            }
            if f.mapLocked == 1 && f.scale == 0 && f.dimension == 0 && f.colorsLen == 65536 {
                let h = MapArtEngine.sha256Hex(value, offset: f.colorsOff, length: f.colorsLen)
                let old = mapColorHash.updateValue(h, forKey: id)
                if let old = old, old != h {
                    removeFromColorIndex(hash: old, id: id)
                }
                var ids = colorHashToIds[h] ?? []
                if !ids.contains(id) {
                    ids.append(id)
                    colorHashToIds[h] = ids
                }
            } else {
                removeColorHash(id)
            }
        }

        private func removeColorHash(_ id: Int64) {
            if let old = mapColorHash.removeValue(forKey: id) {
                removeFromColorIndex(hash: old, id: id)
            }
        }

        private func removeFromColorIndex(hash: String, id: Int64) {
            guard var ids = colorHashToIds[hash] else { return }
            ids.removeAll { $0 == id }
            if ids.isEmpty {
                colorHashToIds.removeValue(forKey: hash)
            } else {
                colorHashToIds[hash] = ids
            }
        }

        private func scanMapUuidRefs(_ v: [UInt8]) {
            let limit = v.count - MapArtEngine.mapUuidPattern.count - 8
            if limit < 0 { return }
            var i = 0
            while i <= limit {
                if v[i] == 4 && v[i + 1] == 8 && v[i + 2] == 0
                    && v[i + 3] == 0x6D // 'm'
                    && MapArtEngine.matchesAt(v, offset: i, pattern: MapArtEngine.mapUuidPattern) {
                    referencedIds.insert(MapArtEngine.readLongLE(v, i + MapArtEngine.mapUuidPattern.count))
                    i += MapArtEngine.mapUuidPattern.count + 7
                }
                i += 1
            }
        }
    }

    private static func startsWith(_ a: [UInt8], _ prefix: [UInt8]) -> Bool {
        if a.count < prefix.count { return false }
        for i in 0..<prefix.count where a[i] != prefix[i] {
            return false
        }
        return true
    }

    private static func matchesAt(_ a: [UInt8], offset: Int, pattern: [UInt8]) -> Bool {
        for i in 0..<pattern.count where a[offset + i] != pattern[i] {
            return false
        }
        return true
    }

    private static func parseMapId(_ userKey: [UInt8]) -> Int64? {
        let s = String(decoding: userKey[mapPrefix.count...], as: UTF8.self)
        if s.isEmpty { return nil }
        return Int64(s)
    }

    private static func scan(dbDir: URL, progress p: (any Progress)?,
                             full: Bool,
                             trackPlayer: Bool = false) throws -> Scan {
        if !isDirectory(dbDir) {
            throw MapArtEngine.EngineException("存档 db 目录不存在：" + dbDir.path)
        }
        try checkCancelled(p)
        let names: [String]
        do {
            names = try FileManager.default.contentsOfDirectory(atPath: dbDir.path)
        } catch {
            throw MapArtEngine.EngineException("无法读取存档 db 目录：" + dbDir.path)
        }
        var tables: [URL] = []
        var logs: [URL] = []
        let s = Scan(progress: p, full: full, trackPlayer: trackPlayer)
        for name in names {
            let f = dbDir.appendingPathComponent(name)
            if !isRegularFile(f) { continue }
            let num = fileNumberOf(name)
            if num > s.maxExistingFileNum { s.maxExistingFileNum = num }
            if name.hasSuffix(".ldb") || name.hasSuffix(".sst") {
                tables.append(f)
            } else if name.hasSuffix(".log") {
                logs.append(f)
            }
        }
        let byNumber: (URL, URL) -> Bool = { a, b in
            let d = fileNumberOf(a.lastPathComponent)
                - fileNumberOf(b.lastPathComponent)
            return d != 0 ? d < 0
                : a.lastPathComponent < b.lastPathComponent
        }
        tables.sort(by: byNumber)
        logs.sort(by: byNumber)

        s.manifest = try readManifest(dbDir: dbDir)
        if s.manifest.lastSequence > s.maxSeq {
            s.maxSeq = s.manifest.lastSequence
        }
        // 只扫 MANIFEST 认可的存活表与当前日志（编号 >= log_number，
        // 或等于 prev_log_number）；孤儿表/旧日志游戏看不见，扫进来
        // 会假撞名、复用不存在的地图、recordCount 虚高。
        // maxExistingFileNum 仍按全部文件算，避免新表号与孤儿文件重名。
        tables.removeAll {
            !s.manifest.liveTables.contains(fileNumberOf($0.lastPathComponent))
        }
        if s.manifest.logNumber > 0 {
            logs.removeAll {
                let n = fileNumberOf($0.lastPathComponent)
                return n < s.manifest.logNumber && n != s.manifest.prevLogNumber
            }
        }

        progress(p, stage: "扫描存档", done: 0, total: -1)
        for t in tables {
            try checkCancelled(p)
            try readTable(file: t, verifyCrc: false) { userKey, seq, type, value in
                try s.onEntry(userKey: userKey, seq: seq, type: type, value: value)
            }
        }
        for log in logs {
            try checkCancelled(p)
            try readLogFile(file: log, strict: false) { payload in
                // WriteBatch：8 字节小端 sequence + 4 字节 count + 条目
                if payload.count < 12 { return }
                let baseSeq = readLongLE(payload, 0)
                let count = Int64(UInt32(bitPattern: readIntLE(payload, 8)))
                if count > 0 && baseSeq + count - 1 > s.maxSeq {
                    s.maxSeq = baseSeq + count - 1
                }
                let c = Cursor(payload)
                c.p = 12
                var idx: Int64 = 0
                while c.p < payload.count {
                    let type = try c.u8()
                    let key = try c.bytes(try c.varint())
                    var value: [UInt8]? = nil
                    if type == 1 {
                        value = try c.bytes(try c.varint())
                    } else if type != 0 {
                        throw MapArtEngine.EngineException("日志文件条目类型异常："
                            + log.lastPathComponent)
                    }
                    try s.onEntry(userKey: key, seq: baseSeq + idx,
                                  type: type, value: value)
                    idx += 1
                }
            }
        }
        progress(p, stage: "扫描存档", done: s.recordCount, total: s.recordCount)
        return s
    }

    /// 文件名中的编号：000123.ldb / MANIFEST-000017 等，无编号返回 0。
    private static func fileNumberOf(_ name: String) -> Int64 {
        if name.hasPrefix("MANIFEST-") {
            return Int64(name.dropFirst("MANIFEST-".count)) ?? 0
        }
        if let dot = name.firstIndex(of: ".") {
            let num = name[..<dot]
            if num.isEmpty { return 0 }
            for ch in num where !ch.isNumber || !ch.isASCII {
                return 0
            }
            return Int64(num) ?? 0
        }
        return 0
    }

    // ================= MANIFEST / log 格式 =================

    private static func readManifest(dbDir: URL) throws -> ManifestInfo {
        let current = dbDir.appendingPathComponent("CURRENT")
        if !isRegularFile(current) {
            throw MapArtEngine.EngineException("存档缺少 CURRENT 文件，不是完整的 LevelDB 目录")
        }
        let curBytes = try readWholeFile(current)
        let manifestName = javaTrim(String(decoding: curBytes, as: UTF8.self))
        if manifestName.isEmpty || manifestName.contains("/")
            || manifestName.contains("\\") {
            throw MapArtEngine.EngineException("CURRENT 内容异常：" + manifestName)
        }
        let manifestFile = dbDir.appendingPathComponent(manifestName)
        if !isRegularFile(manifestFile) {
            throw MapArtEngine.EngineException("MANIFEST 文件不存在：" + manifestName)
        }
        let info = ManifestInfo(file: manifestFile)
        try readLogFile(file: manifestFile, strict: true) { payload in
            try parseVersionEdit(payload, info: info)
        }
        return info
    }

    private static func parseVersionEdit(_ payload: [UInt8],
                                         info: ManifestInfo) throws {
        let c = Cursor(payload)
        while c.p < payload.count {
            let tag = try c.varint()
            switch tag {
            case 1: // comparator 字符串
                try c.skip(try c.varint())
            case 2: // log_number
                info.logNumber = try c.varint()
            case 3: // next_file
                info.nextFile = try c.varint()
            case 4: // last_sequence
                info.lastSequence = try c.varint()
            case 5: // compact_pointer: level + internal key
                _ = try c.varint()
                try c.skip(try c.varint())
            case 6: // deleted_file: level + number
                _ = try c.varint()
                info.liveTables.remove(try c.varint())
            case 7: // new_file: level + number + size + smallest + largest
                _ = try c.varint()
                info.liveTables.insert(try c.varint())
                _ = try c.varint()
                try c.skip(try c.varint())
                try c.skip(try c.varint())
            case 9: // prev_log_number
                info.prevLogNumber = try c.varint()
            default:
                throw MapArtEngine.EngineException("MANIFEST 含未知 VersionEdit 标签：\(tag)")
            }
        }
    }

    /// 读取 LevelDB log 格式文件（32KB 分块，记录头 7 字节：
    /// CRC32 + 长度 + 类型）。strict=true（MANIFEST）：CRC 错误/
    /// 截断/分片不完整都报错；strict=false（.log）：尾部撕裂记录
    /// 按崩溃恢复语义停止读取。
    private static func readLogFile(file: URL, strict: Bool,
                                    handler: ([UInt8]) throws -> Void) throws {
        let data = try readWholeFile(file)
        let fileName = file.lastPathComponent
        var fragment: [UInt8]? = nil
        var pos = 0
        while pos < data.count {
            let blockRemaining = 32768 - (pos % 32768)
            if blockRemaining < 7 {
                // 块尾 padding，跳到下一块
                pos += blockRemaining
                continue
            }
            if data.count - pos < 7 {
                // 尾部不足一个记录头：全零视为 padding，否则撕裂
                if strict && !allZero(data, from: pos, to: data.count) {
                    throw MapArtEngine.EngineException(fileName + " 尾部记录不完整")
                }
                break
            }
            let storedCrc = UInt32(bitPattern: readIntLE(data, pos))
            let len = Int(data[pos + 4]) | (Int(data[pos + 5]) << 8)
            let type = Int(data[pos + 6])
            if storedCrc == 0 && len == 0 && type == 0 {
                // 块尾全零 padding
                pos += blockRemaining
                continue
            }
            if len > blockRemaining - 7 || pos + 7 + len > data.count {
                if strict {
                    throw MapArtEngine.EngineException(fileName + " 记录长度异常")
                }
                break
            }
            let payload = Array(data[(pos + 7)..<(pos + 7 + len)])
            let crc = maskCrc(crc32c(typeByte: type, data: payload))
            if crc != storedCrc {
                if strict {
                    throw MapArtEngine.EngineException(fileName + " CRC 校验失败")
                }
                break
            }
            pos += 7 + len
            switch type {
            case 1: // full
                if fragment != nil && strict {
                    throw MapArtEngine.EngineException(fileName + " 分片记录未结束")
                }
                fragment = nil
                try handler(payload)
            case 2: // first
                fragment = payload
            case 3: // middle
                if fragment == nil {
                    if strict {
                        throw MapArtEngine.EngineException(fileName + " 分片记录缺少起始片")
                    }
                    // 非 strict：跳过该片，继续读后续记录（同 Java 版）
                } else {
                    fragment!.append(contentsOf: payload)
                }
            case 4: // last
                if fragment == nil {
                    if strict {
                        throw MapArtEngine.EngineException(fileName + " 分片记录缺少起始片")
                    }
                } else {
                    fragment!.append(contentsOf: payload)
                    try handler(fragment!)
                    fragment = nil
                }
            default:
                if strict {
                    throw MapArtEngine.EngineException(fileName + " 记录类型异常：\(type)")
                }
                return
            }
        }
        if fragment != nil && strict {
            throw MapArtEngine.EngineException(fileName + " 分片记录不完整")
        }
    }

    private static func allZero(_ data: [UInt8], from: Int, to: Int) -> Bool {
        for i in from..<to where data[i] != 0 {
            return false
        }
        return true
    }

    private static func buildVersionEdit(nextFile: Int64, lastSequence: Int64,
                                         fileNum: Int64, fileSize: Int64,
                                         smallest: [UInt8],
                                         largest: [UInt8]) -> [UInt8] {
        var out: [UInt8] = []
        writeVarint(&out, 3)
        writeVarint(&out, nextFile)
        writeVarint(&out, 4)
        writeVarint(&out, lastSequence)
        writeVarint(&out, 7)
        writeVarint(&out, 0) // level 0
        writeVarint(&out, fileNum)
        writeVarint(&out, fileSize)
        writeVarint(&out, Int64(smallest.count))
        out.append(contentsOf: smallest)
        writeVarint(&out, Int64(largest.count))
        out.append(contentsOf: largest)
        return out
    }

    /// 按 log 格式向文件追加一条记录（必要时补零 padding /
    /// 分片 first-middle-last），返回实际追加字节数（含 padding）。
    private static func appendLogRecord(file: URL, payload: [UInt8]) throws -> Int64 {
        let fileLen = fileSize(of: file)
        var blockOffset = Int(fileLen % 32768)
        var out: [UInt8] = []
        var remaining = payload.count
        var offset = 0
        var first = true
        while true {
            var blockRemaining = 32768 - blockOffset
            if blockRemaining < 7 {
                out.append(contentsOf: [UInt8](repeating: 0, count: blockRemaining))
                blockOffset = 0
                blockRemaining = 32768
            }
            let capacity = blockRemaining - 7
            let fragmentLen = min(remaining, capacity)
            let last = fragmentLen == remaining
            let type = first && last ? 1 : first ? 2 : last ? 4 : 3
            let fragment = Array(payload[offset..<(offset + fragmentLen)])
            let crc = maskCrc(crc32c(typeByte: type, data: fragment))
            writeIntLE(&out, Int32(bitPattern: crc))
            out.append(UInt8(fragmentLen & 0xFF))
            out.append(UInt8((fragmentLen >> 8) & 0xFF))
            out.append(UInt8(type))
            out.append(contentsOf: fragment)
            offset += fragmentLen
            remaining -= fragmentLen
            blockOffset += 7 + fragmentLen
            first = false
            if last { break }
        }
        guard let handle = FileHandle(forWritingAtPath: file.path) else {
            throw MapArtEngine.EngineException("无法打开文件：" + file.lastPathComponent)
        }
        do {
            _ = try handle.seekToEnd()
            try handle.write(contentsOf: Data(out))
            try handle.synchronize()
            try handle.close()
        } catch {
            try? handle.close()
            throw error
        }
        return Int64(out.count)
    }

    // ================= SSTable 读取（逐 block 流式） =================

    private static let tableMagic: UInt64 = 0xdb4775248b80fb57

    private static func readTable(file: URL, verifyCrc: Bool,
                                  handler: ([UInt8], Int64, Int, [UInt8]) throws -> Void) throws {
        let fileName = file.lastPathComponent
        guard let handle = FileHandle(forReadingAtPath: file.path) else {
            throw MapArtEngine.EngineException("无法打开表文件：" + fileName)
        }
        defer { try? handle.close() }
        let fileLen = Int64(try handle.seekToEnd())
        if fileLen < 48 {
            throw MapArtEngine.EngineException("表文件过小：" + fileName)
        }
        try handle.seek(toOffset: UInt64(fileLen - 48))
        let footer = try readExact(handle, count: 48,
                                   error: MapArtEngine.EngineException("表文件过小：" + fileName))
        if UInt64(bitPattern: readLongLE(footer, 40)) != tableMagic {
            throw MapArtEngine.EngineException("表文件魔数不正确：" + fileName)
        }
        let fc = Cursor(footer)
        let metaOff = try fc.varint()
        let metaSize = try fc.varint()
        let indexOff = try fc.varint()
        let indexSize = try fc.varint()
        if verifyCrc {
            // 校验 metaindex CRC（内容丢弃，与 Java 版一致）
            _ = try readBlock(handle, file: file, fileLen: fileLen,
                              offset: metaOff, size: metaSize, verifyCrc: true)
        }
        let indexBlock = try readBlock(handle, file: file, fileLen: fileLen,
                                       offset: indexOff, size: indexSize,
                                       verifyCrc: verifyCrc)
        var handles: [(Int64, Int64)] = []
        try parseBlock(indexBlock, fileName: fileName) { _, value in
            let hc = Cursor(value)
            handles.append((try hc.varint(), try hc.varint()))
        }
        for h in handles {
            let block = try readBlock(handle, file: file, fileLen: fileLen,
                                      offset: h.0, size: h.1,
                                      verifyCrc: verifyCrc)
            try parseBlock(block, fileName: fileName) { ikey, value in
                if ikey.count < 8 {
                    throw MapArtEngine.EngineException("内部键长度异常：" + fileName)
                }
                let tag = UInt64(bitPattern: readLongLE(ikey, ikey.count - 8))
                let userKey = Array(ikey[0..<(ikey.count - 8)])
                try handler(userKey, Int64(bitPattern: tag >> 8),
                            Int(tag & 0xFF), value)
            }
        }
    }

    private static func readExact(_ handle: FileHandle, count: Int,
                                  error: MapArtEngine.EngineException) throws -> [UInt8] {
        var out: [UInt8] = []
        out.reserveCapacity(count)
        while out.count < count {
            guard let chunk = try handle.read(upToCount: count - out.count),
                  !chunk.isEmpty else {
                throw error
            }
            out.append(contentsOf: chunk)
        }
        return out
    }

    private static func readBlock(_ handle: FileHandle, file: URL,
                                  fileLen: Int64, offset: Int64, size: Int64,
                                  verifyCrc: Bool) throws -> [UInt8] {
        let fileName = file.lastPathComponent
        if offset < 0 || size < 0 || offset + size + 5 > fileLen {
            throw MapArtEngine.EngineException("表文件块范围异常：" + fileName)
        }
        try handle.seek(toOffset: UInt64(offset))
        let raw = try readExact(handle, count: Int(size),
                                error: MapArtEngine.EngineException("表文件块范围异常：" + fileName))
        let trailer = try readExact(handle, count: 5,
                                    error: MapArtEngine.EngineException("表文件块范围异常：" + fileName))
        let compressionType = Int(trailer[0])
        if verifyCrc {
            let stored = UInt32(bitPattern: readIntLE(trailer, 1))
            if stored != maskCrc(crc32c(typeByte: compressionType, data: raw)) {
                throw MapArtEngine.EngineException("表文件块 CRC 校验失败：" + fileName)
            }
        }
        if compressionType == 0 { return raw }
        // type 4 = raw deflate；其余按 zlib 封装试（与 Java 版一致）
        return try inflate(raw, nowrap: compressionType == 4, fileName: fileName)
    }

    private static func parseBlock(_ data: [UInt8], fileName: String,
                                   handler: ([UInt8], [UInt8]) throws -> Void) throws {
        if data.count < 4 {
            throw MapArtEngine.EngineException("表文件块过小：" + fileName)
        }
        let restarts = readIntLE(data, data.count - 4)
        if restarts < 0 || Int64(data.count) < 4 + 4 * Int64(restarts) {
            throw MapArtEngine.EngineException("表文件块重启点异常：" + fileName)
        }
        let end = data.count - 4 - 4 * Int(restarts)
        let c = Cursor(data)
        var lastKey: [UInt8] = []
        while c.p < end {
            let shared = try c.varint()
            let nonShared = try c.varint()
            let valueLen = try c.varint()
            if shared < 0 || nonShared < 0 || valueLen < 0
                || shared > Int64(lastKey.count)
                || Int64(c.p) + nonShared + valueLen > Int64(end) {
                throw MapArtEngine.EngineException("表文件块条目异常：" + fileName)
            }
            var key = Array(lastKey[0..<Int(shared)])
            key.append(contentsOf: data[c.p..<(c.p + Int(nonShared))])
            c.p += Int(nonShared)
            let value = Array(data[c.p..<(c.p + Int(valueLen))])
            c.p += Int(valueLen)
            lastKey = key
            try handler(key, value)
        }
    }

    // ================= SSTable 写入（照原型 TableWriter） =================

    private final class BlockBuilder {
        static let restartInterval = 16
        var buf: [UInt8] = []
        var restarts: [Int] = [0]
        var counter = 0
        var lastKey: [UInt8] = []
        var entries = 0

        func add(key: [UInt8], value: [UInt8]) {
            var shared = 0
            if counter < BlockBuilder.restartInterval {
                let limit = min(lastKey.count, key.count)
                while shared < limit && lastKey[shared] == key[shared] {
                    shared += 1
                }
            } else {
                restarts.append(buf.count)
                counter = 0
            }
            MapArtEngine.writeVarint(&buf, Int64(shared))
            MapArtEngine.writeVarint(&buf, Int64(key.count - shared))
            MapArtEngine.writeVarint(&buf, Int64(value.count))
            buf.append(contentsOf: key[shared...])
            buf.append(contentsOf: value)
            lastKey = key
            counter += 1
            entries += 1
        }

        func finish() -> [UInt8] {
            var out = buf
            for r in restarts {
                MapArtEngine.writeIntLE(&out, Int32(r))
            }
            MapArtEngine.writeIntLE(&out, Int32(restarts.count))
            return out
        }

        func sizeEstimate() -> Int {
            buf.count + 4 * (restarts.count + 1)
        }
    }

    private final class TableWriter {
        private let handle: FileHandle
        private var offset: Int64 = 0
        private var dataBlock = BlockBuilder()
        private let indexBlock = BlockBuilder()
        private var pendingHandle: (Int64, Int64)? = nil
        private var lastKey: [UInt8]? = nil
        var smallest: [UInt8]? = nil
        var largest: [UInt8]? = nil

        init(file: URL) throws {
            FileManager.default.createFile(atPath: file.path, contents: nil)
            guard let h = FileHandle(forWritingAtPath: file.path) else {
                throw MapArtEngine.EngineException("无法创建新表文件：" + file.lastPathComponent)
            }
            handle = h
        }

        private func writeBlock(_ raw: [UInt8]) throws -> (Int64, Int64) {
            let comp = MapArtEngine.deflateRaw(raw)
            let data: [UInt8]
            let type: Int
            if comp.count < raw.count - raw.count / 8 {
                data = comp
                type = 4
            } else {
                data = raw
                type = 0
            }
            let blockHandle = (offset, Int64(data.count))
            try handle.write(contentsOf: Data(data))
            try handle.write(contentsOf: Data([UInt8(type)]))
            var crcOut: [UInt8] = []
            MapArtEngine.writeIntLE(
                &crcOut,
                Int32(bitPattern: MapArtEngine.maskCrc(
                    MapArtEngine.crc32c(typeByte: type, data: data))))
            try handle.write(contentsOf: Data(crcOut))
            offset += Int64(data.count) + 5
            return blockHandle
        }

        private func flushData() throws {
            if dataBlock.entries == 0 { return }
            pendingHandle = try writeBlock(dataBlock.finish())
            dataBlock = BlockBuilder()
        }

        func add(ikey: [UInt8], value: [UInt8]) throws {
            if let pending = pendingHandle, let last = lastKey {
                var h: [UInt8] = []
                MapArtEngine.writeVarint(&h, pending.0)
                MapArtEngine.writeVarint(&h, pending.1)
                indexBlock.add(key: last, value: h)
                pendingHandle = nil
            }
            if smallest == nil { smallest = ikey }
            largest = ikey
            lastKey = ikey
            dataBlock.add(key: ikey, value: value)
            if dataBlock.sizeEstimate() >= 262144 {
                try flushData()
            }
        }

        func finish() throws -> Int64 {
            try flushData()
            if let pending = pendingHandle, let last = lastKey {
                var h: [UInt8] = []
                MapArtEngine.writeVarint(&h, pending.0)
                MapArtEngine.writeVarint(&h, pending.1)
                indexBlock.add(key: last, value: h)
                pendingHandle = nil
            }
            let meta = try writeBlock(BlockBuilder().finish())
            let index = try writeBlock(indexBlock.finish())
            var footer: [UInt8] = []
            MapArtEngine.writeVarint(&footer, meta.0)
            MapArtEngine.writeVarint(&footer, meta.1)
            MapArtEngine.writeVarint(&footer, index.0)
            MapArtEngine.writeVarint(&footer, index.1)
            while footer.count < 40 { footer.append(0) }
            MapArtEngine.writeLongLE(&footer,
                                     Int64(bitPattern: MapArtEngine.tableMagic))
            try handle.write(contentsOf: Data(footer))
            offset += 48
            try handle.synchronize()
            try handle.close()
            return offset
        }

        func abort() {
            try? handle.close()
        }
    }

    private static func internalKey(userKey: [UInt8], seq: Int64,
                                    type: Int) -> [UInt8] {
        var ikey = userKey
        let tag = (UInt64(bitPattern: seq) << 8) | UInt64(type & 0xFF)
        for i in 0..<8 {
            ikey.append(UInt8((tag >> UInt64(8 * i)) & 0xFF))
        }
        return ikey
    }

    // ================= CRC32C / varint / 字节序 =================

    private static let crcTable: [UInt32] = buildCrcTable()

    private static func buildCrcTable() -> [UInt32] {
        var table = [UInt32](repeating: 0, count: 256)
        for i in 0..<256 {
            var crc = UInt32(i)
            for _ in 0..<8 {
                crc = (crc >> 1) ^ ((crc & 1) != 0 ? 0x82F63B78 : 0)
            }
            table[i] = crc
        }
        return table
    }

    /// crc32c(typeByte + data)，与 LevelDB 块/MANIFEST 记录的 CRC 口径一致。
    private static func crc32c(typeByte: Int, data: [UInt8]) -> UInt32 {
        var crc: UInt32 = 0xFFFFFFFF
        crc = crcTable[Int((crc ^ UInt32(typeByte & 0xFF)) & 0xFF)] ^ (crc >> 8)
        for b in data {
            crc = crcTable[Int((crc ^ UInt32(b)) & 0xFF)] ^ (crc >> 8)
        }
        return crc ^ 0xFFFFFFFF
    }

    private static func maskCrc(_ crc: UInt32) -> UInt32 {
        ((crc >> 15) | (crc << 17)) &+ 0xa282ead8
    }

    private static func writeVarint(_ out: inout [UInt8], _ value: Int64) {
        var v = UInt64(bitPattern: value)
        while (v & ~UInt64(0x7F)) != 0 {
            out.append(UInt8((v & 0x7F) | 0x80))
            v >>= 7
        }
        out.append(UInt8(v))
    }

    private static func writeIntLE(_ out: inout [UInt8], _ v: Int32) {
        let u = UInt32(bitPattern: v)
        out.append(UInt8(u & 0xFF))
        out.append(UInt8((u >> 8) & 0xFF))
        out.append(UInt8((u >> 16) & 0xFF))
        out.append(UInt8((u >> 24) & 0xFF))
    }

    private static func writeLongLE(_ out: inout [UInt8], _ v: Int64) {
        let u = UInt64(bitPattern: v)
        for i in 0..<8 {
            out.append(UInt8((u >> UInt64(8 * i)) & 0xFF))
        }
    }

    private static func readIntLE(_ b: [UInt8], _ off: Int) -> Int32 {
        Int32(bitPattern: UInt32(b[off])
            | (UInt32(b[off + 1]) << 8)
            | (UInt32(b[off + 2]) << 16)
            | (UInt32(b[off + 3]) << 24))
    }

    private static func readLongLE(_ b: [UInt8], _ off: Int) -> Int64 {
        var v: UInt64 = 0
        for i in stride(from: 7, through: 0, by: -1) {
            v = (v << 8) | UInt64(b[off + i])
        }
        return Int64(bitPattern: v)
    }

    private final class Cursor {
        let b: [UInt8]
        var p = 0

        init(_ b: [UInt8]) { self.b = b }

        func varint() throws -> Int64 {
            var r: UInt64 = 0
            var shift = 0
            while true {
                if p >= b.count {
                    throw MapArtEngine.EngineException("数据截断（varint）")
                }
                let x = b[p]
                p += 1
                r |= UInt64(x & 0x7F) << UInt64(shift)
                if (x & 0x80) == 0 { break }
                shift += 7
                if shift > 63 {
                    throw MapArtEngine.EngineException("varint 过长")
                }
            }
            return Int64(bitPattern: r)
        }

        func u8() throws -> Int {
            if p >= b.count {
                throw MapArtEngine.EngineException("数据截断")
            }
            let v = Int(b[p])
            p += 1
            return v
        }

        func bytes(_ n: Int64) throws -> [UInt8] {
            if n < 0 || Int64(p) + n > Int64(b.count) {
                throw MapArtEngine.EngineException("数据截断")
            }
            let out = Array(b[p..<(p + Int(n))])
            p += Int(n)
            return out
        }

        func skip(_ n: Int64) throws {
            if n < 0 || Int64(p) + n > Int64(b.count) {
                throw MapArtEngine.EngineException("数据截断")
            }
            p += Int(n)
        }
    }

    // ================= NBT 写入（小端） =================

    private static func nbtName(_ out: inout [UInt8], _ name: String) {
        let b = Array(name.utf8)
        out.append(UInt8(b.count & 0xFF))
        out.append(UInt8((b.count >> 8) & 0xFF))
        out.append(contentsOf: b)
    }

    private static func nbtByte(_ out: inout [UInt8], _ name: String, _ v: Int) {
        out.append(1)
        nbtName(&out, name)
        out.append(UInt8(v & 0xFF))
    }

    private static func nbtShort(_ out: inout [UInt8], _ name: String, _ v: Int) {
        out.append(2)
        nbtName(&out, name)
        out.append(UInt8(v & 0xFF))
        out.append(UInt8((v >> 8) & 0xFF))
    }

    private static func nbtInt(_ out: inout [UInt8], _ name: String, _ v: Int32) {
        out.append(3)
        nbtName(&out, name)
        writeIntLE(&out, v)
    }

    private static func nbtLong(_ out: inout [UInt8], _ name: String, _ v: Int64) {
        out.append(4)
        nbtName(&out, name)
        writeLongLE(&out, v)
    }

    private static func nbtString(_ out: inout [UInt8], _ name: String, _ v: String) {
        out.append(8)
        nbtName(&out, name)
        nbtName(&out, v)
    }

    private static func nbtFloat(_ out: inout [UInt8], _ name: String, _ v: Float) {
        out.append(5)
        nbtName(&out, name)
        writeIntLE(&out, Int32(bitPattern: v.bitPattern))
    }

    private static func nbtCompound(_ out: inout [UInt8], _ name: String,
                                    _ body: [UInt8]) {
        out.append(10)
        nbtName(&out, name)
        out.append(contentsOf: body)
        out.append(0)
    }

    private static func nbtListInt(_ out: inout [UInt8], _ name: String,
                                   _ vals: [Int32]) {
        out.append(9)
        nbtName(&out, name)
        out.append(3)
        writeIntLE(&out, Int32(vals.count))
        for v in vals { writeIntLE(&out, v) }
    }

    /// 地图记录：字段顺序/取值照存档实测，总长 65732 字节。
    private static func buildMapRecord(quantizedTile: [UInt8], mapId: Int64,
                                       xCenter: Int32, zCenter: Int32) -> [UInt8] {
        var out: [UInt8] = []
        out.reserveCapacity(65732)
        out.append(10)
        nbtName(&out, "")
        // colors: byte array, 128x128 RGBA
        out.append(7)
        nbtName(&out, "colors")
        writeIntLE(&out, Int32(quantizedTile.count))
        out.append(contentsOf: quantizedTile)
        // decorations: 空列表（元素类型 0）
        out.append(9)
        nbtName(&out, "decorations")
        out.append(0)
        writeIntLE(&out, 0)
        nbtByte(&out, "dimension", 0)
        nbtByte(&out, "fullyExplored", 0)
        nbtShort(&out, "height", 128)
        nbtLong(&out, "mapId", mapId)
        nbtByte(&out, "mapLocked", 1)
        nbtLong(&out, "parentMapId", -1)
        nbtByte(&out, "scale", 0)
        nbtByte(&out, "unlimitedTracking", 0)
        nbtShort(&out, "width", 128)
        nbtInt(&out, "xCenter", xCenter)
        nbtInt(&out, "zCenter", zCenter)
        out.append(0)
        return out
    }

    /// 结构模板。size=[sx,高,宽]，sx=带背板 2 / 无背板 1；
    /// 索引 index=x*sy*sz+y*sz+z，y=0 底行、z=列，
    /// tile 行（顶=0）=高-1-y、列=z。
    /// x=0 展示框层（facing_direction=4），x=1 背板层。
    private static func buildTemplate(width: Int, height: Int, backing: Backing,
                                      cellMapIds: [Int64],
                                      artName: String) -> [UInt8] {
        let sx = backing == .none ? 1 : 2
        let cellsPerLayer = width * height

        // block_position_data：仅展示框格
        var bpd: [UInt8] = []
        for y in 0..<height {
            for z in 0..<width {
                let index = y * width + z
                let row = height - 1 - y
                let col = z
                let mapId = cellMapIds[row * width + col]
                var display: [UInt8] = []
                nbtString(&display, "Name", artName + " \(row + 1)-\(col + 1)")
                var tag: [UInt8] = []
                nbtLong(&tag, "map_uuid", mapId)
                nbtCompound(&tag, "display", display)
                var item: [UInt8] = []
                nbtString(&item, "Name", "minecraft:filled_map")
                nbtByte(&item, "Count", 1)
                nbtCompound(&item, "tag", tag)
                var be: [UInt8] = []
                nbtString(&be, "id", "ItemFrame")
                nbtCompound(&be, "Item", item)
                var cell: [UInt8] = []
                nbtCompound(&cell, "block_entity_data", be)
                nbtCompound(&bpd, String(index), cell)
            }
        }

        // palette
        var paletteList: [UInt8] = []
        paletteList.append(9)
        nbtName(&paletteList, "block_palette")
        paletteList.append(10)
        writeIntLE(&paletteList, Int32(sx))
        // [0] 展示框（照 imagemap 模板：无 val/version）
        var frameStates: [UInt8] = []
        nbtInt(&frameStates, "facing_direction", 4)
        nbtByte(&frameStates, "item_frame_map_bit", 1)
        nbtString(&paletteList, "name", "minecraft:frame")
        nbtCompound(&paletteList, "states", frameStates)
        paletteList.append(0)
        // [1] 背板
        if backing == .smoothStone {
            nbtString(&paletteList, "name", "minecraft:smooth_stone")
            nbtCompound(&paletteList, "states", [])
            nbtShort(&paletteList, "val", 0)
            nbtInt(&paletteList, "version", 18090528)
            paletteList.append(0)
        } else if backing == .quartz {
            var states: [UInt8] = []
            nbtString(&states, "chisel_type", "default")
            nbtString(&states, "pillar_axis", "y")
            nbtString(&paletteList, "name", "minecraft:quartz_block")
            nbtCompound(&paletteList, "states", states)
            nbtShort(&paletteList, "val", 0)
            nbtInt(&paletteList, "version", 17959425)
            paletteList.append(0)
        }

        var def: [UInt8] = []
        def.append(contentsOf: paletteList)
        nbtCompound(&def, "block_position_data", bpd)
        var palette: [UInt8] = []
        nbtCompound(&palette, "default", def)

        // structure
        var structure: [UInt8] = []
        structure.append(9)
        nbtName(&structure, "block_indices")
        structure.append(9)
        writeIntLE(&structure, 2)
        // layer0
        structure.append(3)
        writeIntLE(&structure, Int32(sx * cellsPerLayer))
        for _ in 0..<cellsPerLayer { writeIntLE(&structure, 0) }
        if sx == 2 {
            for _ in 0..<cellsPerLayer { writeIntLE(&structure, 1) }
        }
        // layer1 全 -1
        structure.append(3)
        writeIntLE(&structure, Int32(sx * cellsPerLayer))
        for _ in 0..<(sx * cellsPerLayer) { writeIntLE(&structure, -1) }
        // entities 空列表（元素类型 compound）
        structure.append(9)
        nbtName(&structure, "entities")
        structure.append(10)
        writeIntLE(&structure, 0)
        nbtCompound(&structure, "palette", palette)

        var root: [UInt8] = []
        root.append(10)
        nbtName(&root, "")
        nbtInt(&root, "format_version", 1)
        nbtListInt(&root, "size", [Int32(sx), Int32(height), Int32(width)])
        nbtCompound(&root, "structure", structure)
        nbtListInt(&root, "structure_world_origin", [0, 0, 0])
        root.append(0)
        return root
    }

    // ================= NBT 解析 =================

    private struct MapFields {
        var colorsOff = -1
        var colorsLen = -1
        var mapLocked = -1
        var scale = -1
        var dimension = -1
        var hasCenter = false
        var xCenter: Int32 = 0
        var zCenter: Int32 = 0
    }

    /// 只提取地图记录需要的字段（跳过 colors 本体，只记偏移），
    /// 解析失败返回 nil。
    private static func parseMapFields(_ v: [UInt8]) -> MapFields? {
        do {
            let c = NbtCursor(v)
            if try c.u8() != 10 { return nil }
            _ = try c.name()
            var f = MapFields()
            var hasX = false
            var hasZ = false
            while true {
                let type = try c.u8()
                if type == 0 { break }
                let name = try c.name()
                if type == 7 && name == "colors" {
                    let len = try c.i32()
                    if len < 0 || c.p + Int(len) > v.count { return nil }
                    f.colorsOff = c.p
                    f.colorsLen = Int(len)
                    c.p += Int(len)
                } else if type == 1 && name == "mapLocked" {
                    f.mapLocked = Int(try c.i8())
                } else if type == 1 && name == "scale" {
                    f.scale = Int(try c.i8())
                } else if type == 1 && name == "dimension" {
                    f.dimension = Int(try c.i8())
                } else if type == 3 && name == "xCenter" {
                    f.xCenter = try c.i32()
                    hasX = true
                } else if type == 3 && name == "zCenter" {
                    f.zCenter = try c.i32()
                    hasZ = true
                } else {
                    try c.skipPayload(type)
                }
            }
            f.hasCenter = hasX && hasZ
            return f
        } catch {
            return nil
        }
    }

    private enum NbtValue {
        case byte(Int8)
        case short(Int16)
        case int(Int32)
        case long(Int64)
        case float(Float)
        case double(Double)
        case byteArray([UInt8])
        case string(String)
        case list([NbtValue])
        case compound([String: NbtValue])
        case intArray([Int32])
        case longArray([Int64])
    }

    private final class NbtCursor {
        let b: [UInt8]
        var p = 0

        init(_ b: [UInt8]) { self.b = b }

        func u8() throws -> Int {
            if p < 0 || p >= b.count {
                throw MapArtEngine.EngineException("NBT 数据截断")
            }
            let v = Int(b[p])
            p += 1
            return v
        }

        func i8() throws -> Int8 {
            Int8(bitPattern: UInt8(try u8()))
        }

        func i16() throws -> Int16 {
            if p < 0 || p + 2 > b.count {
                throw MapArtEngine.EngineException("NBT 数据截断")
            }
            let v = UInt16(b[p]) | (UInt16(b[p + 1]) << 8)
            p += 2
            return Int16(bitPattern: v)
        }

        func i32() throws -> Int32 {
            if p < 0 || p + 4 > b.count {
                throw MapArtEngine.EngineException("NBT 数据截断")
            }
            let v = MapArtEngine.readIntLE(b, p)
            p += 4
            return v
        }

        func i64() throws -> Int64 {
            if p < 0 || p + 8 > b.count {
                throw MapArtEngine.EngineException("NBT 数据截断")
            }
            let v = MapArtEngine.readLongLE(b, p)
            p += 8
            return v
        }

        func name() throws -> String {
            let len = Int(UInt16(bitPattern: try i16()))
            if p < 0 || p + len > b.count {
                throw MapArtEngine.EngineException("NBT 数据截断")
            }
            let s = String(decoding: b[p..<(p + len)], as: UTF8.self)
            p += len
            return s
        }

        func skipPayload(_ type: Int) throws {
            try skipPayload(type, depth: 0)
        }

        // 深度上限防恶意嵌套把栈打爆直接崩；负长度必须拦，
        // 否则 p 倒退会在 compound 循环里打转/越界（照安卓版）。
        func skipPayload(_ type: Int, depth: Int) throws {
            if depth > 64 {
                throw MapArtEngine.EngineException("NBT 嵌套过深")
            }
            switch type {
            case 1:
                p += 1
            case 2:
                p += 2
            case 3, 5:
                p += 4
            case 4, 6:
                p += 8
            case 7:
                let len = try i32()
                if len < 0 || p + Int(len) > b.count {
                    throw MapArtEngine.EngineException("NBT 数据截断")
                }
                p += Int(len)
            case 8:
                _ = try name()
            case 9:
                let elem = try u8()
                let len = try i32()
                if len < 0 {
                    throw MapArtEngine.EngineException("NBT 列表长度异常")
                }
                for _ in 0..<len {
                    try skipPayload(elem, depth: depth + 1)
                }
            case 10:
                while true {
                    let t = try u8()
                    if t == 0 { break }
                    _ = try name()
                    try skipPayload(t, depth: depth + 1)
                }
            case 11:
                let len = try i32()
                if len < 0 || Int64(p) + 4 * Int64(len) > Int64(b.count) {
                    throw MapArtEngine.EngineException("NBT 数据截断")
                }
                p += 4 * Int(len)
            case 12:
                let len = try i32()
                if len < 0 || Int64(p) + 8 * Int64(len) > Int64(b.count) {
                    throw MapArtEngine.EngineException("NBT 数据截断")
                }
                p += 8 * Int(len)
            default:
                throw MapArtEngine.EngineException("NBT 标签类型异常：\(type)")
            }
            if p < 0 || p > b.count {
                throw MapArtEngine.EngineException("NBT 数据截断")
            }
        }

        func parsePayload(_ type: Int) throws -> NbtValue {
            try parsePayload(type, depth: 0)
        }

        func parsePayload(_ type: Int, depth: Int) throws -> NbtValue {
            if depth > 64 {
                throw MapArtEngine.EngineException("NBT 嵌套过深")
            }
            switch type {
            case 1:
                return .byte(try i8())
            case 2:
                return .short(try i16())
            case 3:
                return .int(try i32())
            case 4:
                return .long(try i64())
            case 5:
                return .float(Float(bitPattern: UInt32(bitPattern: try i32())))
            case 6:
                return .double(Double(bitPattern: UInt64(bitPattern: try i64())))
            case 7:
                let len = try i32()
                if len < 0 || p + Int(len) > b.count {
                    throw MapArtEngine.EngineException("NBT 数据截断")
                }
                let out = Array(b[p..<(p + Int(len))])
                p += Int(len)
                return .byteArray(out)
            case 8:
                return .string(try name())
            case 9:
                let elem = try u8()
                let len = try i32()
                if len < 0 || Int(len) > b.count {
                    throw MapArtEngine.EngineException("NBT 列表长度异常")
                }
                var list: [NbtValue] = []
                list.reserveCapacity(min(Int(len), 1024))
                for _ in 0..<len {
                    list.append(try parsePayload(elem, depth: depth + 1))
                }
                return .list(list)
            case 10:
                return .compound(try parseCompoundBody(depth: depth + 1))
            case 11:
                let len = try i32()
                if len < 0 || Int64(p) + 4 * Int64(len) > Int64(b.count) {
                    throw MapArtEngine.EngineException("NBT 数据截断")
                }
                var arr: [Int32] = []
                arr.reserveCapacity(Int(len))
                for _ in 0..<len {
                    arr.append(try i32())
                }
                return .intArray(arr)
            case 12:
                let len = try i32()
                if len < 0 || Int64(p) + 8 * Int64(len) > Int64(b.count) {
                    throw MapArtEngine.EngineException("NBT 数据截断")
                }
                var arr: [Int64] = []
                arr.reserveCapacity(Int(len))
                for _ in 0..<len {
                    arr.append(try i64())
                }
                return .longArray(arr)
            default:
                throw MapArtEngine.EngineException("NBT 标签类型异常：\(type)")
            }
        }

        func parseCompoundBody() throws -> [String: NbtValue] {
            try parseCompoundBody(depth: 0)
        }

        func parseCompoundBody(depth: Int) throws -> [String: NbtValue] {
            if depth > 64 {
                throw MapArtEngine.EngineException("NBT 嵌套过深")
            }
            var map: [String: NbtValue] = [:]
            while true {
                let type = try u8()
                if type == 0 { break }
                let name = try name()
                map[name] = try parsePayload(type, depth: depth)
            }
            return map
        }
    }

    private static func parseNbtRoot(_ v: [UInt8]) throws -> [String: NbtValue] {
        let c = NbtCursor(v)
        if try c.u8() != 10 {
            throw MapArtEngine.EngineException("NBT 根节点不是 compound")
        }
        _ = try c.name()
        return try c.parseCompoundBody()
    }

    // ================= 背包预置方块（~local_player） =================
    // 移植自 MC 音乐工坊 iOS MusicExporter.swift 的
    // patchPlayerInventory / writeInventoryList / RawNbtScanner
    // （约 584–1000 行，同仓已验证实现），适配地图画：
    // 结构尺寸 x=带背板 2/无背板 1、y=行数（height）、z=列数
    // （width）；slot<9 时同步 SelectedInventorySlot（工坊注入
    // 路径未同步，地图画按规格补上）；无玩家/删除标记/解析
    // 失败跳过预置、不合成默认玩家（工坊新鲜存档会合成）。

    /// Bedrock 玩家记录键：值为小端 NBT root compound。
    private static let localPlayerKey = Array("~local_player".utf8)

    /// 组装预置结果：成功带 patch 后玩家记录，跳过带原因。
    private static func prepareInventoryPreset(
        scan s: Scan, options o: Options, templateName: String,
        backing: Backing
    ) -> (playerValue: [UInt8]?, report: InventoryPresetReport) {
        let preset = o.inventoryPreset
        let slot = min(35, max(0, preset.slot))
        let count = min(64, max(1, preset.count))
        let isStructure = preset.blockId == "minecraft:structure_block"
        let trimmedName = javaTrim(preset.structureName)
        // 结构名命名空间同样转小写（游戏按小写命名空间找模板，
        // 与模板名规范化同口径）；模板名本身已规范化。
        let structureName = trimmedName.isEmpty
            ? templateName : normalizeTemplateName(trimmedName)
        var report = InventoryPresetReport(
            enabled: preset.enabled, applied: false,
            blockId: preset.blockId,
            blockLabel: InventoryPreset.label(for: preset.blockId),
            slot: slot, count: count,
            structureName: isStructure ? structureName : nil,
            skippedReason: nil)
        if !preset.enabled {
            report.structureName = nil
            return (nil, report)
        }
        func skipped(_ reason: String)
            -> (playerValue: [UInt8]?, report: InventoryPresetReport) {
            report.skippedReason = reason
            return (nil, report)
        }
        if !InventoryPreset.hiddenBlocks.contains(where: { $0.id == preset.blockId }) {
            return skipped("方块类型不支持：" + preset.blockId)
        }
        if isStructure && structureName.utf8.count > 65535 {
            return skipped("结构名太长了")
        }
        if s.localPlayerSeq < 0 {
            return skipped("存档里没有玩家记录（~local_player），"
                           + "先在游戏里进一次这个存档再导入")
        }
        if s.localPlayerType != 1 || s.localPlayerValue == nil {
            return skipped("玩家记录已被删除（最新记录是删除标记），"
                           + "先在游戏里进一次这个存档再导入")
        }
        let size = (backing == .none ? 1 : 2, o.height, o.width)
        do {
            let patched = try patchPlayerInventory(
                s.localPlayerValue!, blockId: preset.blockId,
                slot: slot, count: count,
                structureName: structureName, size: size)
            report.applied = true
            return (patched, report)
        } catch {
            return skipped("玩家记录解析失败，已跳过预置（导入照常）")
        }
    }

    /// 空物品 compound 载荷（字段 + 结束符）。
    private static func writeEmptyItemPayload(_ out: inout [UInt8], slot: Int) {
        nbtByte(&out, "Count", 0)
        nbtShort(&out, "Damage", 0)
        nbtString(&out, "Name", "")
        nbtByte(&out, "Slot", slot)
        nbtByte(&out, "WasPickedUp", 0)
        out.append(0)
    }

    /// 预置物品 compound 载荷（字段 + 结束符），states/tag 照工坊。
    private static func writePresetItemPayload(
        _ out: inout [UInt8], blockId: String, slot: Int, count: Int,
        structureName: String, size: (Int, Int, Int)
    ) {
        var states: [UInt8] = []
        switch blockId {
        case "minecraft:structure_block":
            nbtString(&states, "structure_block_type", "load")
        case "minecraft:command_block", "minecraft:chain_command_block",
             "minecraft:repeating_command_block":
            nbtByte(&states, "conditional_bit", 0)
            nbtInt(&states, "facing_direction", 0)
        case "minecraft:light_block":
            nbtInt(&states, "block_light_level", 15)
        default:
            break
        }
        var block: [UInt8] = []
        nbtString(&block, "name", blockId)
        nbtCompound(&block, "states", states)
        nbtShort(&block, "val", 0)
        nbtInt(&block, "version", 18168865)
        nbtCompound(&out, "Block", block)
        nbtByte(&out, "Count", count)
        nbtShort(&out, "Damage", 0)
        nbtString(&out, "Name", blockId)
        nbtByte(&out, "Slot", slot)
        nbtByte(&out, "WasPickedUp", 0)
        if blockId == "minecraft:structure_block" {
            // 预填加载模式（data=2）：放下即带结构名与尺寸，
            // 进游戏拿出来放下就能加载整面墙。
            var tag: [UInt8] = []
            nbtByte(&tag, "animationMode", 0)
            nbtFloat(&tag, "animationSeconds", 0)
            nbtInt(&tag, "data", 2)
            nbtString(&tag, "dataField", "")
            nbtByte(&tag, "ignoreEntities", 0)
            nbtFloat(&tag, "integrity", 100)
            nbtByte(&tag, "isPowered", 0)
            nbtByte(&tag, "mirror", 0)
            nbtInt(&tag, "redstoneSaveMode", 0)
            nbtByte(&tag, "removeBlocks", 0)
            nbtByte(&tag, "rotation", 0)
            nbtLong(&tag, "seed", 0)
            nbtByte(&tag, "showBoundingBox", 1)
            nbtString(&tag, "structureName", structureName)
            nbtInt(&tag, "xStructureOffset", 0)
            nbtInt(&tag, "xStructureSize", Int32(size.0))
            nbtInt(&tag, "yStructureOffset", 0)
            nbtInt(&tag, "yStructureSize", Int32(size.1))
            nbtInt(&tag, "zStructureOffset", 0)
            nbtInt(&tag, "zStructureSize", Int32(size.2))
            nbtCompound(&out, "tag", tag)
        }
        out.append(0)
    }

    /// Inventory 列表字段：36 格，指定格放预置物品，其余格优先
    /// 原样保留已有物品原始字节，没有则写空位（list 不足 36 补空）。
    private static func writeInventoryField(
        _ out: inout [UInt8], blockId: String, slot: Int, count: Int,
        structureName: String, size: (Int, Int, Int),
        existingItems: [Int: [UInt8]]
    ) {
        out.append(9)
        nbtName(&out, "Inventory")
        out.append(10)
        writeIntLE(&out, 36)
        for s in 0..<36 {
            if s == slot {
                writePresetItemPayload(&out, blockId: blockId, slot: s,
                                       count: count,
                                       structureName: structureName,
                                       size: size)
            } else if let raw = existingItems[s] {
                out.append(contentsOf: raw)
            } else {
                writeEmptyItemPayload(&out, slot: s)
            }
        }
    }

    /// 原始字节跨度扫描器：只定位字段边界、不解码值，patch 时
    /// 逐字段原样拼接，未知字段字节级保留。任何越界/未知类型
    /// 都抛错放弃预置（照工坊 RawNbtScanner）。
    private struct PresetParseFailure: Error {}

    private struct RawField {
        var name: String
        var type: Int
        var start: Int
        var payloadStart: Int
        var end: Int
    }

    private struct RawNbtScanner {
        let data: [UInt8]
        var pos = 0

        mutating func readByte() throws -> Int {
            guard pos < data.count else { throw PresetParseFailure() }
            defer { pos += 1 }
            return Int(data[pos])
        }

        mutating func readShortLength() throws -> Int {
            guard pos + 2 <= data.count else { throw PresetParseFailure() }
            let value = Int(data[pos]) | (Int(data[pos + 1]) << 8)
            pos += 2
            return value
        }

        mutating func readInt32() throws -> Int {
            guard pos + 4 <= data.count else { throw PresetParseFailure() }
            var value: UInt32 = 0
            for i in 0..<4 {
                value |= UInt32(data[pos + i]) << UInt32(8 * i)
            }
            pos += 4
            return Int(Int32(bitPattern: value))
        }

        mutating func skipBytes(_ count: Int) throws {
            guard count >= 0, pos + count <= data.count else {
                throw PresetParseFailure()
            }
            pos += count
        }

        mutating func readName() throws -> String {
            let length = try readShortLength()
            guard pos + length <= data.count else {
                throw PresetParseFailure()
            }
            let name = String(decoding: data[pos..<(pos + length)],
                              as: UTF8.self)
            pos += length
            return name
        }

        mutating func skipPayload(_ type: Int, fieldName: String?,
                                  depth: Int) throws {
            guard depth <= 64 else { throw PresetParseFailure() }
            switch type {
            case 1:
                try skipBytes(1)
            case 2:
                try skipBytes(2)
            case 3, 5:
                try skipBytes(4)
            case 4, 6:
                try skipBytes(8)
            case 7:
                try skipBytes(try readInt32())
            case 8:
                // 真实存档 scriptData 是 type8 但 int32 长度，
                // 其余字符串是 short 长度（照工坊）
                let length = fieldName == "scriptData"
                    ? try readInt32() : try readShortLength()
                try skipBytes(length)
            case 9:
                let elemType = try readByte()
                let length = try readInt32()
                guard length >= 0, length <= data.count else {
                    throw PresetParseFailure()
                }
                for _ in 0..<length {
                    try skipPayload(elemType, fieldName: nil,
                                    depth: depth + 1)
                }
            case 10:
                while true {
                    let fieldType = try readByte()
                    if fieldType == 0 { break }
                    let name = try readName()
                    try skipPayload(fieldType, fieldName: name,
                                    depth: depth + 1)
                }
            case 11:
                let length = try readInt32()
                guard length >= 0, length <= (data.count - pos) / 4 else {
                    throw PresetParseFailure()
                }
                pos += 4 * length
            case 12:
                let length = try readInt32()
                guard length >= 0, length <= (data.count - pos) / 8 else {
                    throw PresetParseFailure()
                }
                pos += 8 * length
            default:
                throw PresetParseFailure()
            }
        }

        /// 读 compound 载荷的字段跨度（pos 停在结束符之后）。
        mutating func readCompoundFields(depth: Int) throws -> [RawField] {
            var fields: [RawField] = []
            while true {
                let start = pos
                let type = try readByte()
                if type == 0 { break }
                let name = try readName()
                let payloadStart = pos
                try skipPayload(type, fieldName: name, depth: depth)
                fields.append(RawField(name: name, type: type,
                                       start: start,
                                       payloadStart: payloadStart,
                                       end: pos))
            }
            return fields
        }
    }

    /// 替换已有玩家 NBT 的 Inventory 指定格，其余字段原始字节
    /// 原样保留；无 Inventory 字段则插入，list 不足 36 补空；
    /// slot<9 时同步 SelectedInventorySlot（无则插入，类型
    /// 不对则整字段替换）；slot>=9 时该字段原样保留。
    /// 解析失败抛 PresetParseFailure，调用方跳过预置。
    private static func patchPlayerInventory(
        _ data: [UInt8], blockId: String, slot: Int, count: Int,
        structureName: String, size: (Int, Int, Int)
    ) throws -> [UInt8] {
        var scanner = RawNbtScanner(data: data)
        guard try scanner.readByte() == 10 else {
            throw PresetParseFailure()
        }
        _ = try scanner.readName()
        let headerEnd = scanner.pos
        let fields = try scanner.readCompoundFields(depth: 0)
        let rootEnd = scanner.pos
        let inventoryFields = fields.filter { $0.name == "Inventory" }
        guard inventoryFields.count <= 1 else {
            throw PresetParseFailure()
        }
        let selectedFields = fields.filter {
            $0.name == "SelectedInventorySlot"
        }
        if slot < 9 {
            guard selectedFields.count <= 1 else {
                throw PresetParseFailure()
            }
        }

        var existingItems: [Int: [UInt8]] = [:]
        if let inventory = inventoryFields.first {
            guard inventory.type == 9 else { throw PresetParseFailure() }
            var invScanner = RawNbtScanner(data: scanner.data)
            invScanner.pos = inventory.payloadStart
            let elemType = try invScanner.readByte()
            let itemCount = try invScanner.readInt32()
            // 空 list 的元素类型各存档写法不一（0/10 都有），
            // 整字段会被重写，不因它放弃；非空必须是 compound。
            guard itemCount >= 0, itemCount <= 36,
                  itemCount == 0 || elemType == 10 else {
                throw PresetParseFailure()
            }
            for _ in 0..<itemCount {
                let itemStart = invScanner.pos
                let itemFields = try invScanner.readCompoundFields(depth: 1)
                let slotFields = itemFields.filter { $0.name == "Slot" }
                guard slotFields.count == 1, slotFields[0].type == 1 else {
                    throw PresetParseFailure()
                }
                let itemSlot = Int(Int8(
                    bitPattern: scanner.data[slotFields[0].payloadStart]))
                guard (0...35).contains(itemSlot),
                      existingItems[itemSlot] == nil else {
                    throw PresetParseFailure()
                }
                existingItems[itemSlot] =
                    Array(scanner.data[itemStart..<invScanner.pos])
            }
            guard invScanner.pos == inventory.end else {
                throw PresetParseFailure()
            }
        }

        var inventoryField: [UInt8] = []
        writeInventoryField(&inventoryField, blockId: blockId, slot: slot,
                            count: count, structureName: structureName,
                            size: size, existingItems: existingItems)
        var selectedField: [UInt8] = []
        nbtInt(&selectedField, "SelectedInventorySlot", Int32(slot))

        var out: [UInt8] = []
        out.append(contentsOf: scanner.data[0..<headerEnd])
        for field in fields {
            if field.name == "Inventory" {
                out.append(contentsOf: inventoryField)
            } else if field.name == "SelectedInventorySlot" && slot < 9 {
                out.append(contentsOf: selectedField)
            } else {
                out.append(contentsOf: scanner.data[field.start..<field.end])
            }
        }
        if inventoryFields.isEmpty {
            out.append(contentsOf: inventoryField)
        }
        if slot < 9 && selectedFields.isEmpty {
            out.append(contentsOf: selectedField)
        }
        out.append(0)
        if rootEnd < scanner.data.count {
            out.append(contentsOf: scanner.data[rootEnd..<scanner.data.count])
        }
        return out
    }

    // ================= 自校验 =================

    private static func verifyNewTable(tableFile: URL, entries: [Entry],
                                       options o: Options, templateName: String,
                                       backing: Backing,
                                       cellMapIds: [Int64], artName: String,
                                       uniqueTiles: [[UInt8]],
                                       needNew: [Int],
                                       uniqueMapIds: [Int64]) throws {
        var back: [String: [UInt8]] = [:]
        try readTable(file: tableFile, verifyCrc: true) { userKey, _, type, value in
            if type != 1 {
                throw MapArtEngine.EngineException("自校验失败：新表含非写入条目")
            }
            back[String(decoding: userKey, as: UTF8.self)] = value
        }
        if back.count != entries.count {
            throw MapArtEngine.EngineException("自校验失败：新表条目数不一致")
        }
        for e in entries {
            let v = back[String(decoding: e.userKey, as: UTF8.self)]
            if v == nil || v! != e.value {
                throw MapArtEngine.EngineException("自校验失败：新表回读内容不一致")
            }
        }
        // 新地图像素与量化 tile 一致 + 关键字段
        for u in needNew {
            let v = back["map_" + String(uniqueMapIds[u])]
            if v == nil || v!.count != 65732 {
                throw MapArtEngine.EngineException("自校验失败：新地图记录长度异常")
            }
            let f = parseMapFields(v!)
            if f == nil || f!.mapLocked != 1 || f!.scale != 0
                || f!.colorsLen != 65536
                || Array(v![f!.colorsOff..<(f!.colorsOff + 65536)]) != uniqueTiles[u] {
                throw MapArtEngine.EngineException("自校验失败：新地图像素不一致")
            }
        }
        // 模板关键字段
        guard let tpl = back["structuretemplate_" + templateName] else {
            throw MapArtEngine.EngineException("自校验失败：模板记录缺失")
        }
        try verifyTemplate(tpl, width: o.width, height: o.height,
                           backing: backing, cellMapIds: cellMapIds,
                           artName: artName)
    }

    private static func verifyTemplate(_ tpl: [UInt8], width: Int, height: Int,
                                       backing: Backing,
                                       cellMapIds: [Int64],
                                       artName: String) throws {
        let sx = backing == .none ? 1 : 2
        let root = try parseNbtRoot(tpl)

        func fail(_ what: String) throws -> Never {
            throw MapArtEngine.EngineException("自校验失败：模板字段异常（" + what + "）")
        }
        func compound(_ v: NbtValue?) -> [String: NbtValue]? {
            if case .compound(let m)? = v { return m }
            return nil
        }
        func list(_ v: NbtValue?) -> [NbtValue]? {
            if case .list(let l)? = v { return l }
            return nil
        }
        func string(_ v: NbtValue?) -> String? {
            if case .string(let s)? = v { return s }
            return nil
        }

        if asLong(root["format_version"]) != 1 { try fail("format_version") }
        guard let size = list(root["size"]), size.count == 3,
              asLong(size[0]) == Int64(sx), asLong(size[1]) == Int64(height),
              asLong(size[2]) == Int64(width) else {
            try fail("size")
        }
        guard let origin = list(root["structure_world_origin"]),
              origin.count == 3,
              asLong(origin[0]) == 0, asLong(origin[1]) == 0,
              asLong(origin[2]) == 0 else {
            try fail("structure_world_origin")
        }
        guard let structure = compound(root["structure"]) else {
            try fail("structure")
        }
        guard let entities = list(structure["entities"]), entities.isEmpty else {
            try fail("entities")
        }
        guard let indices = list(structure["block_indices"]),
              indices.count == 2 else {
            try fail("block_indices")
        }
        guard let layer0 = list(indices[0]), let layer1 = list(indices[1]) else {
            try fail("block_indices")
        }
        let cells = sx * width * height
        if layer0.count != cells || layer1.count != cells {
            try fail("block_indices 长度")
        }
        for i in 0..<cells {
            let expect0: Int64 = i < width * height ? 0 : 1
            if asLong(layer0[i]) != expect0 { try fail("block_indices layer0") }
            if asLong(layer1[i]) != -1 { try fail("block_indices layer1") }
        }
        guard let palette = compound(structure["palette"]),
              let def = compound(palette["default"]) else {
            try fail("palette.default")
        }
        guard let blockPalette = list(def["block_palette"]),
              blockPalette.count == sx else {
            try fail("block_palette")
        }
        guard let frame = compound(blockPalette[0]) else {
            try fail("palette 展示框")
        }
        if string(frame["name"]) != "minecraft:frame" {
            try fail("palette 展示框")
        }
        guard let frameStates = compound(frame["states"]),
              asLong(frameStates["facing_direction"]) == 4,
              asLong(frameStates["item_frame_map_bit"]) == 1 else {
            try fail("展示框 states")
        }
        if backing != .none {
            guard let backEntry = compound(blockPalette[1]) else {
                try fail("背板 palette")
            }
            let expectName = backing == .smoothStone
                ? "minecraft:smooth_stone" : "minecraft:quartz_block"
            let expectVersion: Int64 = backing == .smoothStone ? 18090528 : 17959425
            if string(backEntry["name"]) != expectName
                || asLong(backEntry["val"]) != 0
                || asLong(backEntry["version"]) != expectVersion {
                try fail("背板 palette")
            }
            guard let states = compound(backEntry["states"]) else {
                try fail("背板 states")
            }
            if backing == .quartz
                && (string(states["chisel_type"]) != "default"
                    || string(states["pillar_axis"]) != "y") {
                try fail("石英 states")
            }
            if backing == .smoothStone && !states.isEmpty {
                try fail("平滑石头 states")
            }
        }
        guard let bpd = compound(def["block_position_data"]),
              bpd.count == width * height else {
            try fail("block_position_data")
        }
        for y in 0..<height {
            for z in 0..<width {
                let index = y * width + z
                let row = height - 1 - y
                let cell = compound(bpd[String(index)])
                let be = compound(cell?["block_entity_data"])
                if be == nil || string(be!["id"]) != "ItemFrame" {
                    try fail("ItemFrame")
                }
                let item = compound(be!["Item"])
                if item == nil || string(item!["Name"]) != "minecraft:filled_map"
                    || asLong(item!["Count"]) != 1 {
                    try fail("filled_map 物品")
                }
                let tag = compound(item!["tag"])
                if tag == nil
                    || asLong(tag!["map_uuid"]) != cellMapIds[row * width + z] {
                    try fail("map_uuid")
                }
                let display = compound(tag!["display"])
                let expectName = artName + " \(row + 1)-\(z + 1)"
                if display == nil || string(display!["Name"]) != expectName {
                    try fail("display.Name")
                }
            }
        }
    }

    private static func asLong(_ v: NbtValue?) -> Int64 {
        switch v {
        case .byte(let x): return Int64(x)
        case .short(let x): return Int64(x)
        case .int(let x): return Int64(x)
        case .long(let x): return x
        default: return Int64.min
        }
    }

    // ================= 平台回退实现 =================
    // 以下实现仅在缺少对应系统框架时编译（如 Linux 本地验证）；
    // iOS 上 SHA-256 走 CryptoKit、DEFLATE 走 Compression。

    /// stored-block 原始 DEFLATE 编码（无压缩，合法 RFC 1951 流）。
    /// Compression 编码失败或框架缺失时的回退；写表阈值判定通常
    /// 会因此改存未压缩块（类型 0），功能正确、体积较大。
    private static func deflateStored(_ data: [UInt8]) -> [UInt8] {
        var out: [UInt8] = []
        if data.isEmpty {
            return [0x01, 0x00, 0x00, 0xFF, 0xFF]
        }
        var offset = 0
        while offset < data.count {
            let chunk = min(65535, data.count - offset)
            let isFinal = offset + chunk == data.count
            out.append(isFinal ? 0x01 : 0x00) // BFINAL + BTYPE=00（已字节对齐）
            out.append(UInt8(chunk & 0xFF))
            out.append(UInt8((chunk >> 8) & 0xFF))
            let nlen = ~UInt16(chunk)
            out.append(UInt8(nlen & 0xFF))
            out.append(UInt8(nlen >> 8))
            out.append(contentsOf: data[offset..<(offset + chunk)])
            offset += chunk
        }
        return out
    }

    #if !canImport(CryptoKit)
    /// 纯 Swift SHA-256（FIPS 180-4），无 CryptoKit 时的回退。
    private static func sha256Pure(_ data: [UInt8]) -> [UInt8] {
        let k: [UInt32] = [
            0x428a2f98, 0x71374491, 0xb5c0fbcf, 0xe9b5dba5,
            0x3956c25b, 0x59f111f1, 0x923f82a4, 0xab1c5ed5,
            0xd807aa98, 0x12835b01, 0x243185be, 0x550c7dc3,
            0x72be5d74, 0x80deb1fe, 0x9bdc06a7, 0xc19bf174,
            0xe49b69c1, 0xefbe4786, 0x0fc19dc6, 0x240ca1cc,
            0x2de92c6f, 0x4a7484aa, 0x5cb0a9dc, 0x76f988da,
            0x983e5152, 0xa831c66d, 0xb00327c8, 0xbf597fc7,
            0xc6e00bf3, 0xd5a79147, 0x06ca6351, 0x14292967,
            0x27b70a85, 0x2e1b2138, 0x4d2c6dfc, 0x53380d13,
            0x650a7354, 0x766a0abb, 0x81c2c92e, 0x92722c85,
            0xa2bfe8a1, 0xa81a664b, 0xc24b8b70, 0xc76c51a3,
            0xd192e819, 0xd6990624, 0xf40e3585, 0x106aa070,
            0x19a4c116, 0x1e376c08, 0x2748774c, 0x34b0bcb5,
            0x391c0cb3, 0x4ed8aa4a, 0x5b9cca4f, 0x682e6ff3,
            0x748f82ee, 0x78a5636f, 0x84c87814, 0x8cc70208,
            0x90befffa, 0xa4506ceb, 0xbef9a3f7, 0xc67178f2,
        ]
        var h: [UInt32] = [
            0x6a09e667, 0xbb67ae85, 0x3c6ef372, 0xa54ff53a,
            0x510e527f, 0x9b05688c, 0x1f83d9ab, 0x5be0cd19,
        ]
        var msg = data
        let bitLen = UInt64(data.count) * 8
        msg.append(0x80)
        while msg.count % 64 != 56 { msg.append(0) }
        for i in stride(from: 7, through: 0, by: -1) {
            msg.append(UInt8((bitLen >> UInt64(8 * i)) & 0xFF))
        }
        func rotr(_ x: UInt32, _ n: UInt32) -> UInt32 {
            (x >> n) | (x << (32 - n))
        }
        var w = [UInt32](repeating: 0, count: 64)
        var blockStart = 0
        while blockStart < msg.count {
            for i in 0..<16 {
                let j = blockStart + 4 * i
                w[i] = (UInt32(msg[j]) << 24) | (UInt32(msg[j + 1]) << 16)
                    | (UInt32(msg[j + 2]) << 8) | UInt32(msg[j + 3])
            }
            for i in 16..<64 {
                let s0 = rotr(w[i - 15], 7) ^ rotr(w[i - 15], 18) ^ (w[i - 15] >> 3)
                let s1 = rotr(w[i - 2], 17) ^ rotr(w[i - 2], 19) ^ (w[i - 2] >> 10)
                w[i] = w[i - 16] &+ s0 &+ w[i - 7] &+ s1
            }
            var a = h[0], b = h[1], c = h[2], d = h[3]
            var e = h[4], f = h[5], g = h[6], hh = h[7]
            for i in 0..<64 {
                let s1 = rotr(e, 6) ^ rotr(e, 11) ^ rotr(e, 25)
                let ch = (e & f) ^ (~e & g)
                let t1 = hh &+ s1 &+ ch &+ k[i] &+ w[i]
                let s0 = rotr(a, 2) ^ rotr(a, 13) ^ rotr(a, 22)
                let maj = (a & b) ^ (a & c) ^ (b & c)
                let t2 = s0 &+ maj
                hh = g; g = f; f = e; e = d &+ t1
                d = c; c = b; b = a; a = t1 &+ t2
            }
            h[0] = h[0] &+ a; h[1] = h[1] &+ b
            h[2] = h[2] &+ c; h[3] = h[3] &+ d
            h[4] = h[4] &+ e; h[5] = h[5] &+ f
            h[6] = h[6] &+ g; h[7] = h[7] &+ hh
            blockStart += 64
        }
        var out: [UInt8] = []
        for v in h {
            out.append(UInt8((v >> 24) & 0xFF))
            out.append(UInt8((v >> 16) & 0xFF))
            out.append(UInt8((v >> 8) & 0xFF))
            out.append(UInt8(v & 0xFF))
        }
        return out
    }
    #endif

    #if !canImport(Compression)
    /// 纯 Swift 原始 DEFLATE 解压（RFC 1951），无 Compression
    /// 框架时的回退。算法为标准 canonical Huffman 解码。
    private static func inflatePure(_ raw: [UInt8],
                                    fileName: String) throws -> [UInt8] {
        let reader = InflateBitReader(raw)
        var out: [UInt8] = []
        func fail() throws -> Never {
            throw MapArtEngine.EngineException("表文件解压失败：" + fileName)
        }
        let lengthBase = [3, 4, 5, 6, 7, 8, 9, 10, 11, 13, 15, 17, 19,
                          23, 27, 31, 35, 43, 51, 59, 67, 83, 99, 115,
                          131, 163, 195, 227, 258]
        let lengthExtra = [0, 0, 0, 0, 0, 0, 0, 0, 1, 1, 1, 1, 2, 2, 2,
                           2, 3, 3, 3, 3, 4, 4, 4, 4, 5, 5, 5, 5, 0]
        let distBase = [1, 2, 3, 4, 5, 7, 9, 13, 17, 25, 33, 49, 65, 97,
                        129, 193, 257, 385, 513, 769, 1025, 1537, 2049,
                        3073, 4097, 6145, 8193, 12289, 16385, 24577]
        let distExtra = [0, 0, 0, 0, 1, 1, 2, 2, 3, 3, 4, 4, 5, 5, 6, 6,
                         7, 7, 8, 8, 9, 9, 10, 10, 11, 11, 12, 12, 13, 13]

        while true {
            let bfinal = try reader.bits(1, fileName: fileName)
            let btype = try reader.bits(2, fileName: fileName)
            if btype == 0 {
                // stored：对齐字节边界后 LEN/NLEN + 原始字节
                reader.alignToByte()
                guard reader.pos + 4 <= raw.count else { try fail() }
                let len = Int(raw[reader.pos]) | (Int(raw[reader.pos + 1]) << 8)
                let nlen = Int(raw[reader.pos + 2])
                    | (Int(raw[reader.pos + 3]) << 8)
                reader.pos += 4
                guard len == (nlen ^ 0xFFFF),
                      reader.pos + len <= raw.count else {
                    try fail()
                }
                out.append(contentsOf: raw[reader.pos..<(reader.pos + len)])
                reader.pos += len
            } else if btype == 1 || btype == 2 {
                let litTable: InflateHuffman
                let distTable: InflateHuffman
                if btype == 1 {
                    var litLengths = [Int](repeating: 8, count: 144)
                    litLengths += [Int](repeating: 9, count: 112)
                    litLengths += [Int](repeating: 7, count: 24)
                    litLengths += [Int](repeating: 8, count: 8)
                    litTable = try InflateHuffman(lengths: litLengths,
                                                  fileName: fileName)
                    distTable = try InflateHuffman(
                        lengths: [Int](repeating: 5, count: 30),
                        fileName: fileName)
                } else {
                    let hlit = try reader.bits(5, fileName: fileName) + 257
                    let hdist = try reader.bits(5, fileName: fileName) + 1
                    let hclen = try reader.bits(4, fileName: fileName) + 4
                    let order = [16, 17, 18, 0, 8, 7, 9, 6, 10, 5, 11, 4,
                                 12, 3, 13, 2, 14, 1, 15]
                    var codeLengths = [Int](repeating: 0, count: 19)
                    for i in 0..<hclen {
                        codeLengths[order[i]] =
                            try reader.bits(3, fileName: fileName)
                    }
                    let codeTable = try InflateHuffman(lengths: codeLengths,
                                                       fileName: fileName)
                    var lengths: [Int] = []
                    while lengths.count < hlit + hdist {
                        let sym = try codeTable.decode(reader, fileName: fileName)
                        if sym < 16 {
                            lengths.append(sym)
                        } else if sym == 16 {
                            guard let prev = lengths.last else { try fail() }
                            let rep = 3 + (try reader.bits(2, fileName: fileName))
                            lengths += [Int](repeating: prev, count: rep)
                        } else if sym == 17 {
                            let rep = 3 + (try reader.bits(3, fileName: fileName))
                            lengths += [Int](repeating: 0, count: rep)
                        } else if sym == 18 {
                            let rep = 11 + (try reader.bits(7, fileName: fileName))
                            lengths += [Int](repeating: 0, count: rep)
                        } else {
                            try fail()
                        }
                    }
                    guard lengths.count == hlit + hdist,
                          lengths[256] != 0 else {
                        try fail()
                    }
                    litTable = try InflateHuffman(
                        lengths: Array(lengths[0..<hlit]), fileName: fileName)
                    distTable = try InflateHuffman(
                        lengths: Array(lengths[hlit...]), fileName: fileName)
                }
                while true {
                    let sym = try litTable.decode(reader, fileName: fileName)
                    if sym < 256 {
                        out.append(UInt8(sym))
                    } else if sym == 256 {
                        break
                    } else {
                        let li = sym - 257
                        guard li < lengthBase.count else { try fail() }
                        var length = lengthBase[li]
                        if lengthExtra[li] > 0 {
                            length += try reader.bits(lengthExtra[li],
                                                      fileName: fileName)
                        }
                        let dsym = try distTable.decode(reader,
                                                        fileName: fileName)
                        guard dsym < distBase.count else { try fail() }
                        var dist = distBase[dsym]
                        if distExtra[dsym] > 0 {
                            dist += try reader.bits(distExtra[dsym],
                                                    fileName: fileName)
                        }
                        guard dist >= 1, dist <= out.count else {
                            try fail()
                        }
                        var from = out.count - dist
                        for _ in 0..<length {
                            out.append(out[from])
                            from += 1
                        }
                    }
                    if out.count > (1 << 29) { try fail() }
                }
            } else {
                try fail()
            }
            if bfinal == 1 { break }
        }
        return out
    }

    private final class InflateBitReader {
        let data: [UInt8]
        var pos = 0
        private var bitBuf: UInt32 = 0
        private var bitCnt = 0

        init(_ data: [UInt8]) { self.data = data }

        func bits(_ need: Int, fileName: String) throws -> Int {
            while bitCnt < need {
                guard pos < data.count else {
                    throw MapArtEngine.EngineException("表文件解压失败：" + fileName)
                }
                bitBuf |= UInt32(data[pos]) << UInt32(bitCnt)
                pos += 1
                bitCnt += 8
            }
            let value = Int(bitBuf & ((UInt32(1) << UInt32(need)) - 1))
            bitBuf >>= UInt32(need)
            bitCnt -= need
            return value
        }

        func alignToByte() {
            bitBuf = 0
            bitCnt = 0
        }
    }

    private struct InflateHuffman {
        let counts: [Int]   // 下标为码长 0...15
        let symbols: [Int]  // 按码长排序的符号

        init(lengths: [Int], fileName: String) throws {
            var counts = [Int](repeating: 0, count: 16)
            for len in lengths {
                guard len >= 0 && len <= 15 else {
                    throw MapArtEngine.EngineException("表文件解压失败：" + fileName)
                }
                counts[len] += 1
            }
            if counts[0] == lengths.count {
                throw MapArtEngine.EngineException("表文件解压失败：" + fileName)
            }
            // 检查过订阅（over-subscribed）
            var left = 1
            for len in 1...15 {
                left <<= 1
                left -= counts[len]
                if left < 0 {
                    throw MapArtEngine.EngineException("表文件解压失败：" + fileName)
                }
            }
            var offsets = [Int](repeating: 0, count: 16)
            for len in 1..<15 {
                offsets[len + 1] = offsets[len] + counts[len]
            }
            var symbols = [Int](repeating: 0,
                                count: lengths.count - counts[0])
            for (sym, len) in lengths.enumerated() where len != 0 {
                symbols[offsets[len]] = sym
                offsets[len] += 1
            }
            self.counts = counts
            self.symbols = symbols
        }

        func decode(_ reader: InflateBitReader,
                    fileName: String) throws -> Int {
            var code = 0
            var first = 0
            var index = 0
            for len in 1...15 {
                code |= try reader.bits(1, fileName: fileName)
                let count = counts[len]
                if code - first < count {
                    return symbols[index + (code - first)]
                }
                index += count
                first = (first + count) << 1
                code <<= 1
            }
            throw MapArtEngine.EngineException("表文件解压失败：" + fileName)
        }
    }
    #endif
}
