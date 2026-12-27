import SwiftUI
import PhotosUI
import UniformTypeIdentifiers
import UIKit
import CryptoKit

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
struct ImportZipFailure: Error {
    let underlying: Error
    let result: MapArtEngine.Result
}

