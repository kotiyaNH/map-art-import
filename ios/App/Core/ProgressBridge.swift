import Foundation

// MARK: - 引擎进度桥
//
// 引擎在后台线程回调进度、轮询取消标志：本类负责线程安全地接住
// 两者，UI 更新由 MapArtStore 切回主线程。每个忙碌操作新建一个
// 实例，旧操作的迟到回调靠实例身份识别、不会盖新操作的文案。

final class ProgressAdapter: MapArtEngine.Progress {
    private let lock = NSLock()
    private var cancelledFlag = false
    private var lastStage = ""
    private var lastSent = Date.distantPast

    /// 进度文案回调（后台线程调用，接收方自己切主线程）。
    var onUpdate: ((String) -> Void)?

    func onProgress(stage: String, done: Int64, total: Int64) {
        // 解压逐文件回调，文件多时别把主线程刷爆：
        // 同阶段 0.1 秒内只发一次，换阶段立即发。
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
        lock.lock()
        defer { lock.unlock() }
        return cancelledFlag
    }

    func cancel() {
        lock.lock()
        cancelledFlag = true
        lock.unlock()
    }
}

/// 引擎已写入工作副本、但打包 zip 失败/被取消：与引擎阶段失败
/// 分开处理，否则用户重试只会撞上「模板名已存在」还不知道为什么。
/// 带回引擎结果留作 pending：不改设置再点导入只重新打包。
struct PendingPackFailure: Error {
    let underlying: Error
    let result: MapArtEngine.Result
}
