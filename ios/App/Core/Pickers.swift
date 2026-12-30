import PhotosUI
import UIKit
import UniformTypeIdentifiers

// MARK: - UIKit 系统选择器（不用 SwiftUI presentation 修饰符）
//
// 同一 View 叠 .alert + .fileImporter + .photosPicker + .fileExporter
// 多个 presentation 修饰符会互相冲突，选择器弹不出/点了没反应。
// 全部改走 UIKit 官方选择器，从 key window 顶层 present，SwiftUI 侧
// 只留自己的 sheet/alert。
//
// 防叠规则：已有弹窗在场时不再叠第二个（连点按钮会叠出两个选择器，
// 关掉一个底下还有一个），返回 false 让调用方给用户反馈；弹窗正在
// 消失动画中时排队重试（刚关掉 sheet 就点选择，不能点了没反应）。
// 调用方若先关自己的 sheet 再调这里，排队重试能兜住动画间隙。
//
// 所有入口必须在主线程调用（SwiftUI 按钮动作天然满足）。

private final class DocumentPickerDelegate: NSObject,
    UIDocumentPickerDelegate {
    var onPick: ((URL) -> Void)?
    /// 批量多选回调（设了它就走多选，urls 原样全交调用方消费）。
    var onPickMultiple: (([URL]) -> Void)?
    var onCancel: (() -> Void)?

    func documentPicker(_ controller: UIDocumentPickerViewController,
                        didPickDocumentsAt urls: [URL]) {
        if let onPickMultiple {
            if urls.isEmpty { onCancel?() } else { onPickMultiple(urls) }
        } else if let url = urls.first {
            onPick?(url)
        } else {
            onCancel?()
        }
        PickerPresenter.release(self)
    }

    func documentPickerWasCancelled(
        _ controller: UIDocumentPickerViewController) {
        onCancel?()
        PickerPresenter.release(self)
    }
}

private final class PhotoPickerDelegate: NSObject,
    PHPickerViewControllerDelegate {
    var onData: ((Data) -> Void)?
    /// 批量多选回调：读出的图（数据 + 文件名，按选择顺序）与
    /// 读不出来的张数；一张都读不出来走 onError。
    var onBatchItems: (([(data: Data, name: String)], Int) -> Void)?
    var onError: (() -> Void)?
    var onStarted: (() -> Void)?
    var onCancel: (() -> Void)?

    func picker(_ picker: PHPickerViewController,
                didFinishPicking results: [PHPickerResult]) {
        guard let provider = results.first?.itemProvider else {
            picker.dismiss(animated: true)
            onCancel?()
            PickerPresenter.release(self)
            return
        }
        // 读图是异步的：先通知调用方进入忙碌状态，免得这段时间里
        // 用户又点一次选择、两张图竞态互相覆盖。
        onStarted?()
        picker.dismiss(animated: true)
        // 先把回调取出来捕获，读完再释放 delegate，
        // 不能提前 release，否则回调跟着 delegate 一起没了。
        let onData = self.onData
        let onError = self.onError
        if let onBatchItems = self.onBatchItems {
            loadBatch(results: results, onBatchItems: onBatchItems,
                      onError: onError)
            return
        }
        provider.loadDataRepresentation(
            forTypeIdentifier: UTType.image.identifier) { data, _ in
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

    /// 批量读图：并行读、按选择顺序回填，单张读不出来只计失败
    /// 张数不拖垮整批；文件名取 suggestedName（无则「相册图片N」），
    /// 批量画名就取它。
    private func loadBatch(
        results: [PHPickerResult],
        onBatchItems: @escaping ([(data: Data, name: String)], Int) -> Void,
        onError: (() -> Void)?) {
        let lock = NSLock()
        var slots: [(data: Data, name: String)?] =
            Array(repeating: nil, count: results.count)
        let group = DispatchGroup()
        for (index, result) in results.enumerated() {
            let provider = result.itemProvider
            let name = provider.suggestedName
                ?? "相册图片\(index + 1)"
            group.enter()
            provider.loadDataRepresentation(
                forTypeIdentifier: UTType.image.identifier) { data, _ in
                if let data {
                    lock.lock()
                    slots[index] = (data: data, name: name)
                    lock.unlock()
                }
                group.leave()
            }
        }
        group.notify(queue: .main) {
            PickerPresenter.release(self)
            let items = slots.compactMap { $0 }
            if items.isEmpty {
                onError?()
            } else {
                onBatchItems(items, results.count - items.count)
            }
        }
    }
}

enum PickerPresenter {
    /// delegate 是弱引用，present 期间靠这里强持有，回调/取消后释放。
    /// 只在主线程访问（入口与 delegate 回调都在主线程）。
    private static var retained: [AnyObject] = []

    fileprivate static func release(_ object: AnyObject) {
        retained.removeAll { $0 === object }
    }

    private static func rootViewController() -> UIViewController? {
        let scenes = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
        let scene = scenes.first { $0.activationState == .foregroundActive }
            ?? scenes.first
        let window = scene?.keyWindow ?? scene?.windows.first
        return window?.rootViewController
    }

    /// 能不能弹：无弹窗在场、或在场弹窗正在消失（排队重试）才行。
    private static func canPresent() -> Bool {
        guard let root = rootViewController() else { return false }
        guard let presented = root.presentedViewController else {
            return true
        }
        return presented.isBeingDismissed
    }

    private static func present(_ viewController: UIViewController,
                                attempt: Int = 0) {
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

    private static func presentDocumentPicker(
        _ picker: UIDocumentPickerViewController,
        onPick: @escaping (URL) -> Void,
        onCancel: (() -> Void)?) -> Bool {
        guard canPresent() else { return false }
        let delegate = DocumentPickerDelegate()
        delegate.onPick = onPick
        delegate.onCancel = onCancel
        picker.delegate = delegate
        retained.append(delegate)
        present(picker)
        return true
    }

    private static func presentDocumentPickerMultiple(
        _ picker: UIDocumentPickerViewController,
        onPickMultiple: @escaping ([URL]) -> Void,
        onCancel: (() -> Void)?) -> Bool {
        guard canPresent() else { return false }
        let delegate = DocumentPickerDelegate()
        delegate.onPickMultiple = onPickMultiple
        delegate.onCancel = onCancel
        picker.delegate = delegate
        retained.append(delegate)
        present(picker)
        return true
    }

    /// 选存档：类型放宽（zip + mcworld 动态类型 + .data 兜底，
    /// 保证 zip/.mcworld 不灰），asCopy 拿到副本，原存档不被修改，
    /// 也无需 security scope。返回 false 表示没弹出来，
    /// 调用方要给用户反馈，不能点了没反应。
    @discardableResult
    static func presentSavePicker(
        onPick: @escaping (URL) -> Void,
        onCancel: (() -> Void)? = nil) -> Bool {
        var types: [UTType] = [.zip, .data]
        if let mcworld = UTType(filenameExtension: "mcworld") {
            types.append(mcworld)
        }
        let picker = UIDocumentPickerViewController(
            forOpeningContentTypes: types, asCopy: true)
        picker.allowsMultipleSelection = false
        return presentDocumentPicker(picker, onPick: onPick,
                                     onCancel: onCancel)
    }

    /// 从文件选图片（asCopy 副本，调用方用完负责删）。
    @discardableResult
    static func presentImageFilePicker(
        onPick: @escaping (URL) -> Void,
        onCancel: (() -> Void)? = nil) -> Bool {
        let picker = UIDocumentPickerViewController(
            forOpeningContentTypes: [.image], asCopy: true)
        picker.allowsMultipleSelection = false
        return presentDocumentPicker(picker, onPick: onPick,
                                     onCancel: onCancel)
    }

    /// 批量队列从文件多选图片（asCopy 副本，调用方用完负责删；
    /// 超出队列上限的截断与明说在调用方）。
    @discardableResult
    static func presentBatchImageFilePicker(
        onPick: @escaping ([URL]) -> Void,
        onCancel: (() -> Void)? = nil) -> Bool {
        let picker = UIDocumentPickerViewController(
            forOpeningContentTypes: [.image], asCopy: true)
        picker.allowsMultipleSelection = true
        return presentDocumentPickerMultiple(picker,
                                             onPickMultiple: onPick,
                                             onCancel: onCancel)
    }

    /// 批量队列从相册多选图片：selectionLimit 由调用方按
    /// 「队列上限 - 当前队列数」传入，不让用户选超了再静默丢。
    @discardableResult
    static func presentBatchPhotoPicker(
        limit: Int,
        onItems: @escaping ([(data: Data, name: String)], Int) -> Void,
        onError: @escaping () -> Void,
        onStarted: @escaping () -> Void,
        onCancel: (() -> Void)? = nil) -> Bool {
        guard canPresent() else { return false }
        var configuration = PHPickerConfiguration(photoLibrary: .shared())
        configuration.filter = .images
        configuration.selectionLimit = max(1, limit)
        let picker = PHPickerViewController(configuration: configuration)
        let delegate = PhotoPickerDelegate()
        delegate.onBatchItems = onItems
        delegate.onError = onError
        delegate.onStarted = onStarted
        delegate.onCancel = onCancel
        picker.delegate = delegate
        retained.append(delegate)
        present(picker)
        return true
    }

    /// 从相册选图片（PHPicker 进程外选择，不需要相册权限弹窗）。
    /// onStarted 在用户选好、开始异步读图时回调，调用方据此占忙碌；
    /// 取消走 onCancel（可不传，默认无提示）。
    @discardableResult
    static func presentPhotoPicker(
        onData: @escaping (Data) -> Void,
        onError: @escaping () -> Void,
        onStarted: @escaping () -> Void,
        onCancel: (() -> Void)? = nil) -> Bool {
        guard canPresent() else { return false }
        var configuration = PHPickerConfiguration(photoLibrary: .shared())
        configuration.filter = .images
        configuration.selectionLimit = 1
        let picker = PHPickerViewController(configuration: configuration)
        let delegate = PhotoPickerDelegate()
        delegate.onData = onData
        delegate.onError = onError
        delegate.onStarted = onStarted
        delegate.onCancel = onCancel
        picker.delegate = delegate
        retained.append(delegate)
        present(picker)
        return true
    }

    /// 保存副本到文件 App 选的位置（asCopy，导出文件保留供分享）。
    /// 真保存成功才回调 onSaved，取消不算。
    @discardableResult
    static func presentExport(url: URL,
                              onSaved: @escaping () -> Void,
                              onCancel: (() -> Void)? = nil) -> Bool {
        let picker = UIDocumentPickerViewController(
            forExporting: [url], asCopy: true)
        return presentDocumentPicker(picker,
                                     onPick: { _ in onSaved() },
                                     onCancel: onCancel)
    }

    /// 分享新存档（附带使用说明文本，接收方不用再问怎么用）。
    /// 真分享出去才回调 onShared，用户取消不算。
    @discardableResult
    static func presentShare(url: URL, text: String? = nil,
                             onShared: @escaping () -> Void) -> Bool {
        guard canPresent() else { return false }
        var items: [Any] = [url]
        if let text, !text.isEmpty { items.append(text) }
        let activity = UIActivityViewController(activityItems: items,
                                                applicationActivities: nil)
        activity.completionWithItemsHandler = { _, completed, _, _ in
            if completed { onShared() }
        }
        present(activity)
        return true
    }
}
