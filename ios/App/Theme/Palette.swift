import SwiftUI
import PhotosUI
import UniformTypeIdentifiers
import UIKit
import CryptoKit

// MARK: - 橙线界面（双线游荡 + 原生 Liquid Glass + iPad 自适应三栏，逻辑不动）
//
// 质感：陶土橙双线全屏不规律游荡（装饰层不吞触摸），正文卡实色，
// 玻璃只给承载层（底栏/分段/主按钮/开关滑杆），iPhone 悬浮玻璃底栏、
// iPad 三栏无底栏；衬线大标题、简约短名、深浅适配。
// 布局按宽度三档：≥1024pt 双面板内嵌三栏；700–1023pt 右面板内嵌、
// 左面板抽屉；iPhone / Split View 窄宽双抽屉，画布永远优先不被挤没。
// 标题栏三键是真功能（iOS 不能真最小化/退出，不假装）：
// — 收起左右面板只留画布；▢ 专注画布开关（连菜单/工具栏一起收）；
// ✕ 清空当前项目回到初始状态（先确认）。
// 选择器仍全部走 UIKit 官方选择器（PickerPresenter），SwiftUI 侧只有一个 alert
// 和一个 sheet，避免 presentation 修饰符互相冲突（v0.1.0 真机教训）。

extension Color {
    init(rgb: UInt32) {
        self.init(red: Double((rgb >> 16) & 0xFF) / 255,
                  green: Double((rgb >> 8) & 0xFF) / 255,
                  blue: Double(rgb & 0xFF) / 255)
    }
}

/// 胶囊按钮：高度 ≥44pt。白字主操作走原生 Liquid Glass（橙色 tint），
/// 正文按钮实色——玻璃只给承载层，不糊满一屏。
/// 主按钮玻璃面 / 正文按钮实色面，二选一不叠层。
struct OrangeButtonSurface: ViewModifier {
    let background: Color
    let border: Color
    let glass: Bool
    let pressed: Bool
    func body(content: Content) -> some View {
        if glass {
            content.glassEffect(.regular.tint(background).interactive(),
                                in: Capsule())
        } else {
            content
                .background(background.opacity(pressed ? 0.72 : 1),
                            in: Capsule())
                .overlay(Capsule().stroke(border, lineWidth: 1))
        }
    }
}

/// 双根橙线完全动态游荡：控制点以不同频率/相位正弦叠加持续漂移，
/// 一会儿左一会儿右、甩动打圈横穿，永不静止（减少动态时除外）。
/// 地图画自己的语言：线穿过中段的地图块拼图格（带 1-1 编号的展示框墙
/// 暗示），不抄网站/工坊构图。纯装饰，绝不吞触摸。
