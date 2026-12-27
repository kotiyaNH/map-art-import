import SwiftUI
import PhotosUI
import UniformTypeIdentifiers
import UIKit
import CryptoKit

struct ProButtonStyle: ButtonStyle {
    let background: Color
    let foreground: Color
    let border: Color
    var fillWidth = false
    var horizontalPadding: CGFloat = 16
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.subheadline.weight(.semibold))
            .lineLimit(1)
            .minimumScaleFactor(0.8)
            .foregroundStyle(foreground)
            .padding(.horizontal, horizontalPadding)
            .frame(maxWidth: fillWidth ? .infinity : nil, minHeight: 44)
            .modifier(OrangeButtonSurface(background: background,
                                          border: border,
                                          glass: foreground == .white,
                                          pressed: configuration.isPressed))
            .scaleEffect(configuration.isPressed ? 0.97 : 1)
            .animation(.spring(response: 0.28, dampingFraction: 0.8),
                       value: configuration.isPressed)
            .opacity(isEnabled ? 1 : 0.4)
    }
}

enum InfoSheet: String, Identifiable {
    case done, help, about, estimate, dedup, browserOpenSave, browserOpenImage, browserSave, onboarding, settings
    var id: String { rawValue }
}

extension View {
    /// 正文实色卡：大圆角连续曲线裁切 + 橙调描边（面板/画布共用）。
    func cardStyle(border: Color) -> some View {
        self.clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous)
                .stroke(border, lineWidth: 1))
    }

    /// 栏面透明，让橙线从栏后游过；只留指定边发丝线分层。
    func barSurface(border: Color, edge: Alignment) -> some View {
        self.overlay(alignment: edge) {
            Rectangle().fill(border).frame(height: 1)
        }
    }
}

/// 面板布局三档（按可用宽度，不按设备型号——Split View / Stage Manager
/// 窗口宽度才是真的）：regular 双面板内嵌，medium 右内嵌左抽屉，
/// compact 双抽屉。旧版 ≥700pt 就三栏，700pt 时画布只剩约 150pt，是真 bug。
enum PanelLayout {
    case compact, medium, regular
    var leftInline: Bool { self == .regular }
    var rightInline: Bool { self != .compact }
    static func forWidth(_ width: CGFloat) -> PanelLayout {
        if width >= 1024 { return .regular }
        if width >= 700 { return .medium }
        return .compact
    }
}

