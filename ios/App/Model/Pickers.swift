import SwiftUI
import PhotosUI
import UniformTypeIdentifiers
import UIKit
import CryptoKit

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
