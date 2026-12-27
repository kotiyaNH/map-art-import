import SwiftUI
import PhotosUI
import UniformTypeIdentifiers
import UIKit
import CryptoKit

struct OrangeLinesView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme

    /// 锚点（归一化坐标）：横穿全屏、在拼图格区打圈、再甩向对侧。
    /// 每点漂移幅度/频率/相位各不相同，轨迹永不重复成固定线。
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

    /// 地图块拼图格：4×3 展示框墙暗示 + 行-列编号，线从格间穿过。
    private func drawTileGrid(_ context: inout GraphicsContext,
                              size: CGSize) {
        let cols = 4, rows = 3
        let cell = max(12, min(size.width, size.height) * 0.16)
        let originX = (size.width - cell * CGFloat(cols)) / 2
        let originY = size.height * 0.40
        let stroke = Color(rgb: 0xD97757)
            .opacity(colorScheme == .dark ? 0.13 : 0.16)
        for r in 0..<rows {
            for c in 0..<cols {
                let rect = CGRect(x: originX + CGFloat(c) * cell + 2,
                                  y: originY + CGFloat(r) * cell + 2,
                                  width: cell - 4, height: cell - 4)
                context.stroke(Path(roundedRect: rect, cornerRadius: 6),
                               with: .color(stroke), lineWidth: 1)
                let label = Text("\(r + 1)-\(c + 1)")
                    .font(.system(size: 8))
                    .foregroundColor(stroke)
                context.draw(label,
                             at: CGPoint(x: rect.minX + 11, y: rect.maxY - 8))
            }
        }
    }

    private func draw(_ context: inout GraphicsContext, size: CGSize,
                      time: Double) {
        // 首帧布局尺寸可能为 0：负宽高矩形会让 CoreGraphics 断言闪退，先守卫
        guard size.width > 8, size.height > 8 else { return }
        let t = time.truncatingRemainder(dividingBy: 3600)
        drawTileGrid(&context, size: size)
        let thick = smoothPath(points(in: size, time: t, mirror: false))
        let thin = smoothPath(points(in: size, time: t * 0.82 + 40,
                                     mirror: true))
        context.stroke(thin,
                       with: .color(Color(rgb: colorScheme == .dark
                                          ? 0xC97B54 : 0xE8A87C)
                           .opacity(0.75)),
                       style: StrokeStyle(lineWidth: 1.4, lineCap: .round))
        context.stroke(thick,
                       with: .color(Color(rgb: 0xD97757)
                           .opacity(colorScheme == .dark ? 0.85 : 0.9)),
                       style: StrokeStyle(lineWidth: 2.6, lineCap: .round))
    }

    var body: some View {
        Group {
            if reduceMotion {
                Canvas { context, size in draw(&context, size: size, time: 0) }
            } else {
                TimelineView(.animation(minimumInterval: 1.0 / 30.0)) {
                    timeline in
                    Canvas { context, size in
                        draw(&context, size: size,
                             time: timeline.date
                                 .timeIntervalSinceReferenceDate)
                    }
                }
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

