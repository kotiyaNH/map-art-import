import SwiftUI

/// 双根主题线完全动态游荡（颜色随主题 accent 色相）：控制点以不同频率 / 相位正弦叠加持续漂移，
/// 一会儿左一会儿右、甩动打圈横穿，永不静止（减少动态时静态一帧）。
/// 纯线条、无圆点、无装饰格；纯装饰层，绝不吞触摸。
/// 首帧延迟 0.3s 淡入，TimelineView 不抢首帧布局。
struct OrangeLinesView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme
    @State private var visible = false
    /// 60s 后冻结静止：开屏引导久置不持续重绘发烫。
    @State private var frozen = false
    @State private var frozenTime: Double = 0

    /// 锚点（归一化坐标）：横穿全屏、打圈、再甩向对侧。
    /// 每点漂移幅度 / 频率 / 相位各不相同，轨迹永不重复成固定线。
    private static let anchors: [(x: Double, y: Double, ax: Double, ay: Double,
                                  fx: Double, fy: Double, phase: Double)] = [
        (-0.06, 0.14, 0.10, 0.09, 0.31, 0.47, 0.0),
        (0.34, 0.08, 0.22, 0.10, 0.23, 0.41, 1.7),
        (0.82, 0.20, 0.18, 0.13, 0.37, 0.29, 3.1),
        (0.58, 0.38, 0.26, 0.11, 0.27, 0.53, 0.6),
        (0.30, 0.50, 0.20, 0.14, 0.43, 0.31, 2.4),
        (0.62, 0.58, 0.24, 0.12, 0.29, 0.49, 4.2),
        (0.88, 0.74, 0.16, 0.13, 0.39, 0.27, 1.1),
        (0.42, 0.86, 0.25, 0.10, 0.25, 0.45, 5.0),
        (1.06, 0.94, 0.10, 0.08, 0.33, 0.39, 2.9),
    ]

    private func points(in size: CGSize, time: Double,
                        mirror: Bool) -> [CGPoint] {
        Self.anchors.map { a in
            let dx = a.ax * sin(time * a.fx * 2 * .pi + a.phase)
                + a.ax * 0.45 * sin(time * a.fy * 3.7 + a.phase * 2.3)
            let dy = a.ay * cos(time * a.fy * 2 * .pi + a.phase * 1.3)
                + a.ay * 0.45 * sin(time * a.fx * 4.3 + a.phase)
            let x = mirror ? 1 - (a.x + dx) : a.x + dx
            return CGPoint(x: x * size.width, y: (a.y + dy) * size.height)
        }
    }

    /// Catmull-Rom 平滑成贝塞尔，点数克制（9 点）保帧率。
    private func smoothPath(_ pts: [CGPoint]) -> Path {
        var path = Path()
        guard pts.count > 2 else { return path }
        path.move(to: pts[0])
        for i in 0..<(pts.count - 1) {
            let p0 = pts[max(0, i - 1)], p1 = pts[i]
            let p2 = pts[i + 1], p3 = pts[min(pts.count - 1, i + 2)]
            let c1 = CGPoint(x: p1.x + (p2.x - p0.x) / 6,
                             y: p1.y + (p2.y - p0.y) / 6)
            let c2 = CGPoint(x: p2.x - (p3.x - p1.x) / 6,
                             y: p2.y - (p3.y - p1.y) / 6)
            path.addCurve(to: p2, control1: c1, control2: c2)
        }
        return path
    }

    private func draw(_ context: inout GraphicsContext, size: CGSize,
                      time: Double) {
        // 首帧布局尺寸可能为 0：负宽高会让 CoreGraphics 断言闪退，先守卫
        guard size.width > 8, size.height > 8 else { return }
        let t = time.truncatingRemainder(dividingBy: 3600)
        let thick = smoothPath(points(in: size, time: t, mirror: false))
        let thin = smoothPath(points(in: size, time: t * 0.82 + 40,
                                     mirror: true))
        context.stroke(thin,
                       with: .color(Palette.lineSoftColor(colorScheme)
                           .opacity(0.75)),
                       style: StrokeStyle(lineWidth: 1.4, lineCap: .round))
        context.stroke(thick,
                       with: .color(Palette.lineColor(colorScheme)
                           .opacity(colorScheme == .dark ? 0.85 : 0.9)),
                       style: StrokeStyle(lineWidth: 2.6, lineCap: .round))
    }

    var body: some View {
        Group {
            if reduceMotion || frozen {
                Canvas { context, size in
                    draw(&context, size: size,
                         time: reduceMotion ? 0 : frozenTime)
                }
            } else {
                // 20fps 足够顺滑，比 30fps 省电不烫。
                TimelineView(.animation(minimumInterval: 1.0 / 20.0)) {
                    timeline in
                    Canvas { context, size in
                        draw(&context, size: size,
                             time: timeline.date
                                 .timeIntervalSinceReferenceDate)
                    }
                }
            }
        }
        .opacity(visible ? 1 : 0)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .task {
            // 延迟淡入：首帧先出静态界面，橙线随后浮现
            try? await Task.sleep(nanoseconds: 300_000_000)
            if reduceMotion {
                visible = true
            } else {
                withAnimation(.easeIn(duration: 0.6)) { visible = true }
            }
            // 60s 静止：冻结在当前帧，不再 TimelineView 重绘。
            try? await Task.sleep(nanoseconds: 60_000_000_000)
            guard !Task.isCancelled else { return }
            frozenTime = Date().timeIntervalSinceReferenceDate
            frozen = true
        }
    }
}
