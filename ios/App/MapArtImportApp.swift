import SwiftUI
import UIKit

/// 入口极简：只挂 ContentView、主题种子 tint、深浅/主题选择与外部文件转发。
/// 业务状态全在 Screens / Core，入口不持有模型。
/// iPhone 横屏放开（画布沉浸，其余页照常）；iPad 全方向。
/// 注：Info.plist 方向清单在 project.yml，须同步加横屏两项
/// 才能真正生效（版本线负责，本文件先把运行时口径定好）。
final class AppDelegate: NSObject, UIApplicationDelegate {
    func application(
        _ application: UIApplication,
        supportedInterfaceOrientationsFor window: UIWindow?
    ) -> UIInterfaceOrientationMask {
        UIDevice.current.userInterfaceIdiom == .pad
            ? .all : .allButUpsideDown
    }
}

@main
struct MapArtImportApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self)
    private var appDelegate
    // 深浅色：0 跟随系统 1 浅色 2 深色，持久化冷启动保留
    @AppStorage("schemeChoice") private var schemeChoice = 0
    // 主题：与 ContentView 同键监听，切换即时重绘全 App（Palette 读默认值）
    @AppStorage(Palette.themeIdKey) private var themeId = "orange"
    @AppStorage(Palette.customHexKey)
    private var customHex = Palette.defaultCustomHex

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environment(\.themeRevision, themeId + "|" + customHex)
                .tint(Palette.seedColor)
                .preferredColorScheme(
                    Palette.preferredScheme(choice: schemeChoice))
                .onOpenURL { url in
                    // 转发通知给 Screens（关 sheet + 打开外部存档），
                    // 入口不直接碰模型，避免与界面状态打架
                    NotificationCenter.default.post(
                        name: .mapArtOpenURL, object: url)
                }
        }
    }
}
