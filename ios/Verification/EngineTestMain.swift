//
//  EngineTestMain.swift
//  引擎命令行测试（非 App 代码，不进 Xcode 工程）。
//
//  编译运行（Mac 或装有 Swift 工具链的 Linux）：
//    swiftc -O App/MapArtEngine.swift Verification/EngineTestMain.swift \
//        -o /tmp/mapart-engine-test
//    /tmp/mapart-engine-test [prototype-db/db 路径]
//
//  把源 db 复制到 /tmp 临时目录后依次跑：scanDb 基线、
//  4x4/5bit/平滑石头背板 mapart:海报1、撞名报错、
//  2x2 无背板、2x2/4bit 石英背板，并校验 Result 与文件增量一致。
//  测试图为整数运算确定性生成（渐变+图形+条纹），与
//  Verification/verify_port.py 的 make_tiles 逐像素一致；
//  与安卓 EngineTest 的 AWT 测试图不同（字体渲染不可复刻），
//  因此增量字节数不与安卓 26,259 逐字节相等，只应同量级。
//  像素/模板/原有记录哈希的独立回读校验见 verify_port.py。
//

import Foundation

var checks = 0
func check(_ cond: Bool, _ msg: String) {
    checks += 1
    if !cond {
        print("FAIL \(msg)")
        exit(1)
    }
    print("  PASS \(msg)")
}

final class PrintProgress: MapArtEngine.Progress {
    func onProgress(stage: String, done: Int64, total: Int64) {
        print("    progress: \(stage) \(done)/\(total)")
    }
    func isCancelled() -> Bool { false }
}

/// 确定性测试图：渐变 + 椭圆/矩形/三角形（alpha 混合）+ 底部条纹。
/// 与 verify_port.py 的 make_tiles 整数运算逐项一致。
func makeTiles(width w: Int, height h: Int, variant: Int) -> [[UInt8]] {
    let W = w * 128
    let H = h * 128
    func blend(_ dst: Int, _ src: Int, _ alpha: Int) -> Int {
        (src * alpha + dst * (255 - alpha)) / 255
    }
    var pixels = [UInt8](repeating: 0, count: W * H * 4)
    for y in 0..<H {
        for x in 0..<W {
            var r = (x * 255 / max(1, W - 1) + variant * 37) & 0xFF
            var g = (y * 255 / max(1, H - 1) + variant * 91) & 0xFF
            var b = ((x + y) * 255 / max(1, W + H - 2) + variant * 53) & 0xFF
            // 椭圆
            let cx = W * 3 / 8, cy = H * 3 / 8, rx = W / 4, ry = H / 4
            let dx = x - cx, dy = y - cy
            if dx * dx * ry * ry + dy * dy * rx * rx <= rx * rx * ry * ry {
                r = blend(r, 255, 200); g = blend(g, 180, 200); b = blend(b, 40, 200)
            }
            // 矩形
            if x >= W / 2 && x < W / 2 + W / 3 && y >= H / 2 && y < H / 2 + H / 3 {
                r = blend(r, 30, 190); g = blend(g, 90, 190); b = blend(b, 200, 190)
            }
            // 三角形 (3W/4,10) (W-10,H/3) (W/2+20,H/3)：同侧符号法
            let ax = W * 3 / 4, ay = 10
            let bx = W - 10, by = H / 3
            let cx2 = W / 2 + 20, cy2 = H / 3
            func sign(_ px: Int, _ py: Int, _ qx: Int, _ qy: Int,
                      _ rx2: Int, _ ry2: Int) -> Int {
                (px - rx2) * (qy - ry2) - (qx - rx2) * (py - ry2)
            }
            let d1 = sign(x, y, ax, ay, bx, by)
            let d2 = sign(x, y, bx, by, cx2, cy2)
            let d3 = sign(x, y, cx2, cy2, ax, ay)
            let hasNeg = d1 < 0 || d2 < 0 || d3 < 0
            let hasPos = d1 > 0 || d2 > 0 || d3 > 0
            if !(hasNeg && hasPos) {
                r = blend(r, 40, 200); g = blend(g, 200, 200); b = blend(b, 120, 200)
            }
            // 底部条纹（代替安卓版文字）
            if y >= H - 24 {
                let v = ((x / 8) + variant) % 2 == 0 ? 255 : 0
                r = v; g = v; b = v
            }
            let i = (y * W + x) * 4
            pixels[i] = UInt8(r)
            pixels[i + 1] = UInt8(g)
            pixels[i + 2] = UInt8(b)
            pixels[i + 3] = 255
        }
    }
    var tiles: [[UInt8]] = []
    for row in 0..<h {
        for col in 0..<w {
            var tile = [UInt8](repeating: 0, count: 65536)
            for y in 0..<128 {
                for x in 0..<128 {
                    let src = ((row * 128 + y) * W + col * 128 + x) * 4
                    let dst = (y * 128 + x) * 4
                    tile[dst] = pixels[src]
                    tile[dst + 1] = pixels[src + 1]
                    tile[dst + 2] = pixels[src + 2]
                    tile[dst + 3] = pixels[src + 3]
                }
            }
            tiles.append(tile)
        }
    }
    return tiles
}

func dbBytes(_ db: URL) -> Int64 {
    var sum: Int64 = 0
    let names = (try? FileManager.default.contentsOfDirectory(atPath: db.path)) ?? []
    for name in names {
        let attrs = try? FileManager.default.attributesOfItem(
            atPath: db.appendingPathComponent(name).path)
        sum += (attrs?[.size] as? NSNumber)?.int64Value ?? 0
    }
    return sum
}

func fileSizes(_ db: URL) -> [String: Int64] {
    var out: [String: Int64] = [:]
    let names = (try? FileManager.default.contentsOfDirectory(atPath: db.path)) ?? []
    for name in names {
        let attrs = try? FileManager.default.attributesOfItem(
            atPath: db.appendingPathComponent(name).path)
        out[name] = (attrs?[.size] as? NSNumber)?.int64Value ?? -1
    }
    return out
}

// MARK: - 主流程

let home = FileManager.default.homeDirectoryForCurrentUser.path
let srcPath = CommandLine.arguments.count > 1
    ? CommandLine.arguments[1]
    : home + "/workspace/minecraft-map-art-import/prototype-db/db"
let srcDb = URL(fileURLWithPath: srcPath)
let workRoot = URL(fileURLWithPath: NSTemporaryDirectory())
    .appendingPathComponent("mapart-ios-engine-test-\(ProcessInfo.processInfo.processIdentifier)")
let db = workRoot.appendingPathComponent("db")
do {
    try FileManager.default.createDirectory(at: db, withIntermediateDirectories: true)
    for name in try FileManager.default.contentsOfDirectory(atPath: srcDb.path) {
        try FileManager.default.copyItem(
            at: srcDb.appendingPathComponent(name),
            to: db.appendingPathComponent(name))
    }
} catch {
    print("复制源 db 失败：\(error)")
    exit(1)
}
print("源 db（只读）: \(srcDb.path)")
print("临时副本: \(db.path)")

do {
    let info = try MapArtEngine.scanDb(dbDir: db, progress: nil)
    print("scanDb: templates=\(info.templateNames.count) "
        + "mapCount=\(info.mapCount) recordCount=\(info.recordCount)")
    check(!info.templateNames.contains("mapart:海报1"), "scanDb 无待导入模板名")

    // [1] 4x4 平滑石头背板
    print("[1] 4x4 quantBits=5 smoothStone mapart:海报1")
    let tiles4 = makeTiles(width: 4, height: 4, variant: 1)
    let o1 = MapArtEngine.Options(width: 4, height: 4, quantBits: 5,
                                  templateName: "mapart:海报1",
                                  artName: "海报1", backing: .smoothStone)
    let estimate = MapArtEngine.estimateDelta(tiles: tiles4, options: o1)
    print("  estimateDelta = \(estimate) 字节")
    check(estimate > 0, "estimateDelta > 0")
    var bytesBefore = dbBytes(db)
    let r1 = try MapArtEngine.importTiles(dbDir: db, tiles: tiles4,
                                          options: o1, progress: PrintProgress())
    var delta = dbBytes(db) - bytesBefore
    print("  db 增量实测=\(delta) Result.dbDeltaBytes=\(r1.dbDeltaBytes) "
        + "estimate=\(estimate)（安卓 AWT 测试图实测 26259，图不同仅同量级）")
    check(r1.newMapCount == 16, "newMapCount=16（实际 \(r1.newMapCount)）")
    check(r1.reusedMapCount == 0, "reusedMapCount=0")
    check(r1.dbDeltaBytes == delta, "Result.dbDeltaBytes 与实测增量一致")
    check(r1.templateName == "mapart:海报1", "Result.templateName 正确")

    // [2] 撞名
    print("[2] 同名再导入应报错且 db 不变")
    let snap = fileSizes(db)
    var threw = false
    do {
        _ = try MapArtEngine.importTiles(dbDir: db, tiles: tiles4,
                                         options: o1, progress: nil)
    } catch let e as MapArtEngine.EngineException {
        threw = true
        print("  收到 EngineException: \(e.message)")
        check(e.message.contains("模板名已存在"), "撞名报错信息正确")
    }
    check(threw, "撞名导入抛 EngineException")
    check(fileSizes(db) == snap, "撞名后文件清单/大小不变")

    // [3] 2x2 无背板
    print("[3] 2x2 quantBits=5 none mapart:无背板1")
    let tiles2a = makeTiles(width: 2, height: 2, variant: 2)
    let o2 = MapArtEngine.Options(width: 2, height: 2, quantBits: 5,
                                  templateName: "mapart:无背板1",
                                  artName: "无背板1", backing: .none)
    bytesBefore = dbBytes(db)
    let r2 = try MapArtEngine.importTiles(dbDir: db, tiles: tiles2a,
                                          options: o2, progress: nil)
    delta = dbBytes(db) - bytesBefore
    print("  db 增量实测=\(delta)")
    check(r2.newMapCount == 4 && r2.reusedMapCount == 0, "无背板 new=4 reused=0")
    check(r2.dbDeltaBytes == delta, "无背板 dbDeltaBytes 与实测一致")

    // [4] 2x2 石英背板 4bit
    print("[4] 2x2 quantBits=4 quartz mapart:石英1")
    let tiles2b = makeTiles(width: 2, height: 2, variant: 3)
    let o3 = MapArtEngine.Options(width: 2, height: 2, quantBits: 4,
                                  templateName: "mapart:石英1",
                                  artName: "石英1", backing: .quartz)
    bytesBefore = dbBytes(db)
    let r3 = try MapArtEngine.importTiles(dbDir: db, tiles: tiles2b,
                                          options: o3, progress: nil)
    delta = dbBytes(db) - bytesBefore
    print("  db 增量实测=\(delta)")
    check(r3.newMapCount == 4 && r3.reusedMapCount == 0, "石英 new=4 reused=0")
    check(r3.dbDeltaBytes == delta, "石英 dbDeltaBytes 与实测一致")

    let infoAfter = try MapArtEngine.scanDb(dbDir: db, progress: nil)
    print("导入后 scanDb: templates=\(infoAfter.templateNames.count) "
        + "mapCount=\(infoAfter.mapCount) recordCount=\(infoAfter.recordCount)")
    check(infoAfter.templateNames.isSuperset(
        of: ["mapart:海报1", "mapart:无背板1", "mapart:石英1"]),
        "scanDb 含 3 个新模板")
    check(infoAfter.mapCount == info.mapCount + 24, "mapCount 增加 24")
    check(infoAfter.recordCount == info.recordCount + 27,
          "recordCount 增加 27（17+5+5）")
    print("ALL PASS, checks=\(checks), 临时副本保留在 \(db.path)")
} catch {
    print("FAIL 意外错误：\(error)")
    exit(1)
}
