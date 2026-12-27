import SwiftUI

/// 入口极简：只挂 ContentView、陶土橙 tint、深浅选择与外部文件转发。
/// 业务状态全在 Screens / Core，入口不持有模型。
@main
struct MapArtImportApp: App {
    // 深浅色：0 跟随系统 1 浅色 2 深色，持久化冷启动保留
    @AppStorage("schemeChoice") private var schemeChoice = 0

    var body: some Scene {
        WindowGroup {
            ContentView()
                .tint(Palette.terracotta)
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
