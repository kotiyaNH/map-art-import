import SwiftUI

// MARK: - 画布（从零重写）
//
// 预览就是游戏里的样子+ 块间双描边网格 + 点选地图块 +
// 捏合缩放 0.25–4（超出双向滚动）+ 顶部/左侧标尺 + 底部说明栏三态 +
// 空状态卡 + 预览未生成态。网格/标尺按预览图自身块数画：设置刚改、
// 预览重算中时不拉伸旧图冒充新设置。

struct CanvasPanel: View {
    @ObservedObject var store: MapArtStore
    let ink: Ink
    let actions: ScreenActions
    @Binding var selectedCol: Int
    @Binding var selectedRow: Int
    @Binding var zoom: CGFloat
    @Binding var baseZoom: CGFloat
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(spacing: 0) {
            GeometryReader { geo in
                content(size: geo.size)
                    .frame(width: geo.size.width, height: geo.size.height)
                    .overlay(alignment: .topLeading) {
                        // 预览过期角标：旧图还在、设置已变重算中，
                        // 明说不拿旧图冒充当前设置。
                        if store.processedImage != nil
                            && !store.previewReady {
                            Label("预览已过期 · 重算中",
                                  systemImage: "arrow.clockwise")
                                .font(.system(size: UiSize.small)
                                    .weight(.semibold))
                                .foregroundStyle(ink.amberText)
                                .padding(.horizontal, 12)
                                .frame(minHeight: 36)
                                .background(ink.amberBg, in: Capsule())
                                .overlay(Capsule()
                                    .stroke(ink.border, lineWidth: 1))
                                .padding(12)
                                .accessibilityLabel("预览已过期，正在重算")
                        }
                    }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            Text(caption)
                .font(.system(size: UiSize.small))
                .foregroundStyle(ink.secondary)
                .lineLimit(2)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 14)
                .padding(.vertical, 12)
                .barSurface(border: ink.border, edge: .top)
        }
        .background(ink.canvas)
    }

    private var caption: String {
        if store.sourceImage == nil {
            return "打开存档、选择图片后在这里预览拼图 · 默认另外导出，原存档不动"
        }
        if store.saveLabel == nil {
            return "预览就是游戏里的样子 · 还差一步：打开存档"
        }
        return "预览就是游戏里的样子 · \(store.gridW) × \(store.gridH) 块 · 每块 128×128 · 点预览选块，捏合缩放 · 缩放 \(Int((zoom * 100).rounded()))% · 透明处会变黑"
    }

    @ViewBuilder
    private func content(size: CGSize) -> some View {
        if let preview = store.processedImage {
            previewScroll(preview, size: size)
        } else if store.sourceImage != nil {
            pendingPreview
        } else {
            emptyCanvas
        }
    }

    // MARK: 预览 + 标尺 + 缩放滚动

    private func previewScroll(_ preview: UIImage, size: CGSize) -> some View {
        let pixelW = CGFloat(preview.cgImage?.width ?? store.gridW * 128)
        let pixelH = CGFloat(preview.cgImage?.height ?? store.gridH * 128)
        let aspect = pixelW / max(pixelH, 1)
        // 适配画布（已扣除说明栏，仅留标尺与边距），再乘缩放倍数
        let fit = fitSize(aspect: aspect, in: size)
        let displayW = fit.width * zoom
        let displayH = fit.height * zoom
        // 标尺按预览图本身的块数（设置刚改、预览重算中时旧图块数才是真的）
        let blocksW = max(1, Int(pixelW) / 128)
        let blocksH = max(1, Int(pixelH) / 128)
        let needsScroll = zoom > 1.01
            || displayW + 68 > size.width
            || displayH + 58 > size.height
        return ScrollView([.horizontal, .vertical],
                          showsIndicators: needsScroll) {
            VStack(alignment: .leading, spacing: 4) {
                topRuler(width: displayW, blocks: blocksW)
                    .padding(.leading, 32)
                HStack(alignment: .top, spacing: 4) {
                    leftRuler(height: displayH, blocks: blocksH)
                        .frame(width: 28)
                    previewImage(preview, width: displayW, height: displayH)
                }
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 16)
            .frame(minWidth: size.width, minHeight: max(0, size.height),
                   alignment: .center)
        }
        .scrollDisabled(!needsScroll)
        .simultaneousGesture(magnifyGesture)
    }

    /// 预览适配画布的尺寸（留标尺与边距），不含缩放倍数。
    private func fitSize(aspect: CGFloat, in size: CGSize) -> CGSize {
        let availW = max(80, size.width - 72)
        let availH = max(80, size.height - 62)
        var width = min(availW, availH * aspect)
        var height = width / aspect
        if height > availH {
            height = availH
            width = height * aspect
        }
        return CGSize(width: width, height: height)
    }

    private var magnifyGesture: some Gesture {
        MagnifyGesture()
            .onChanged { value in
                zoom = min(4, max(0.25, baseZoom * value.magnification))
            }
            .onEnded { _ in baseZoom = zoom }
    }

    private func previewImage(_ image: UIImage, width: CGFloat,
                              height: CGFloat) -> some View {
        // 网格按预览图本身算（像素 = 块数×128）
        let pixelW = image.cgImage?.width ?? store.gridW * 128
        let pixelH = image.cgImage?.height ?? store.gridH * 128
        let blocksW = max(1, pixelW / 128)
        let blocksH = max(1, pixelH / 128)
        let cellW = width / CGFloat(blocksW)
        let cellH = height / CGFloat(blocksH)
        return ZStack(alignment: .topLeading) {
            ZStack(alignment: .topLeading) {
                Image(uiImage: image)
                    .interpolation(.none) // 像素块分明，与游戏内一致
                    .resizable()
                    .frame(width: width, height: height)
                Canvas { context, canvasSize in
                    // 首帧/极小尺寸守卫：负尺寸路径会触发 CoreGraphics 断言
                    guard canvasSize.width > 8, canvasSize.height > 8 else {
                        return
                    }
                    let cw = canvasSize.width / CGFloat(blocksW)
                    let ch = canvasSize.height / CGFloat(blocksH)
                    var path = Path()
                    if blocksW > 1 {
                        for i in 1..<blocksW {
                            path.move(to: CGPoint(x: CGFloat(i) * cw, y: 0))
                            path.addLine(to: CGPoint(
                                x: CGFloat(i) * cw, y: canvasSize.height))
                        }
                    }
                    if blocksH > 1 {
                        for i in 1..<blocksH {
                            path.move(to: CGPoint(x: 0, y: CGFloat(i) * ch))
                            path.addLine(to: CGPoint(
                                x: canvasSize.width, y: CGFloat(i) * ch))
                        }
                    }
                    // 白+黑双描边：亮图暗图上网格都看得见
                    context.stroke(path, with: .color(.black.opacity(0.55)),
                                   lineWidth: 3)
                    context.stroke(path, with: .color(.white.opacity(0.85)),
                                   lineWidth: 1.5)
                }
                .frame(width: width, height: height)
            }
            .clipShape(RoundedRectangle(cornerRadius: 4))
            .overlay(RoundedRectangle(cornerRadius: 4)
                .stroke(ink.border, lineWidth: 1))
            if selectedCol <= blocksW && selectedRow <= blocksH {
                Rectangle()
                    .strokeBorder(Color.black, lineWidth: 6)
                    .overlay(Rectangle()
                        .strokeBorder(Color.white, lineWidth: 4))
                    .overlay(Rectangle()
                        .strokeBorder(ink.accent, lineWidth: 2))
                    .frame(width: cellW, height: cellH)
                    .offset(x: CGFloat(selectedCol - 1) * cellW,
                            y: CGFloat(selectedRow - 1) * cellH)
                    .allowsHitTesting(false)
            }
        }
        .frame(width: width, height: height)
        .contentShape(Rectangle())
        .onTapGesture(coordinateSpace: .local) { location in
            Haptics.selection()
            // 预览还是旧块数时也不能选出当前网格之外的块
            let maxCol = min(blocksW, max(1, store.gridW))
            let maxRow = min(blocksH, max(1, store.gridH))
            withAnimation(reduceMotion ? nil
                          : .spring(response: 0.3,
                                    dampingFraction: 0.85)) {
                selectedCol = min(maxCol,
                                  max(1, Int(location.x / max(cellW, 1)) + 1))
                selectedRow = min(maxRow,
                                  max(1, Int(location.y / max(cellH, 1)) + 1))
            }
        }
        .accessibilityLabel("拼图预览 \(blocksW) 列 \(blocksH) 行，已选行 \(selectedRow) 列 \(selectedCol)")
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment:
                selectedCol = min(blocksW, selectedCol + 1)
            case .decrement:
                selectedCol = max(1, selectedCol - 1)
            @unknown default:
                break
            }
        }
    }

    /// 顶部标尺：刻度按块，数字标块号 1…N，与编号 1-1 一致；
    /// 块数 >6 步长 2、>12 步长 4。
    private func topRuler(width: CGFloat, blocks: Int) -> some View {
        let blocks = max(1, blocks)
        let labelStep = blocks > 12 ? 4 : (blocks > 6 ? 2 : 1)
        return ZStack(alignment: .topLeading) {
            ForEach(0...blocks, id: \.self) { i in
                let x = width * CGFloat(i) / CGFloat(blocks)
                Rectangle()
                    .fill(ink.secondary)
                    .frame(width: 1, height: i % labelStep == 0 ? 9 : 5)
                    .offset(x: x - 0.5, y: 13)
                if i > 0 && ((i - 1) % labelStep == 0 || i == blocks) {
                    Text("\(i)")
                        .font(.system(size: UiSize.small))
                        .lineLimit(1)
                        .foregroundStyle(ink.secondary)
                        .frame(width: 24, alignment: .center)
                        .offset(x: x - width / CGFloat(blocks) / 2 - 12, y: 0)
                }
            }
        }
        .frame(width: width, height: 22, alignment: .topLeading)
        .accessibilityHidden(true)
    }

    /// 左侧标尺：刻度按行。
    private func leftRuler(height: CGFloat, blocks: Int) -> some View {
        let blocks = max(1, blocks)
        let labelStep = blocks > 12 ? 4 : (blocks > 6 ? 2 : 1)
        return ZStack(alignment: .topLeading) {
            ForEach(0...blocks, id: \.self) { i in
                let y = height * CGFloat(i) / CGFloat(blocks)
                Rectangle()
                    .fill(ink.secondary)
                    .frame(width: i % labelStep == 0 ? 9 : 5, height: 1)
                    .offset(x: 19, y: y - 0.5)
                if i > 0 && ((i - 1) % labelStep == 0 || i == blocks) {
                    Text("\(i)")
                        .font(.system(size: UiSize.small))
                        .lineLimit(1)
                        .foregroundStyle(ink.secondary)
                        .frame(width: 18, alignment: .trailing)
                        .offset(x: 0, y: y - height / CGFloat(blocks) / 2 - 6)
                }
            }
        }
        .frame(width: 28, height: height, alignment: .topLeading)
        .accessibilityHidden(true)
    }

    // MARK: 预览未生成 / 空状态

    private var pendingPreview: some View {
        // 大字号/矮窗口时可滚动，不溢出画布
        ScrollView {
            VStack(spacing: 12) {
                if store.busyMessage == nil && !store.rotating {
                    Image(systemName: "exclamationmark.triangle")
                        .font(.system(size: 34))
                        .foregroundStyle(ink.secondary)
                    Text("预览还没生成好")
                        .foregroundStyle(ink.secondary)
                    Button("重新计算预览") { store.refreshPreview() }
                        .buttonStyle(ProButtonStyle(background: ink.toolbarBg,
                                                    foreground: .primary,
                                                    border: ink.border))
                } else {
                    ProgressView()
                    Text(store.rotating ? "旋转中…" : "预览生成中…")
                        .foregroundStyle(ink.secondary)
                }
            }
            .frame(maxWidth: .infinity)
            .padding(24)
        }
    }

    private var emptyCanvas: some View {
        // 大字号/矮窗口时整卡可滚动，不溢出画布
        ScrollView { emptyCanvasCard }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var emptyCanvasCard: some View {
        VStack(spacing: 16) {
            Image(systemName: "map")
                .font(.system(size: 44))
                .foregroundStyle(ink.accent)
                .accessibilityHidden(true)
            Text("还没有图片")
                .font(.system(size: UiSize.body).weight(.semibold))
            Text("1. 打开存档（网易加密 / 解密 zip / .mcworld 都行，加密的自动解密）\n2. 选择要拼成地图画的图片\n3. 在属性页调尺寸、画质、命名，点「导入生成」")
                .font(.system(size: UiSize.small))
                .foregroundStyle(ink.secondary)
                .multilineTextAlignment(.center)
            // 窄屏 / 大字号时两按钮上下排，不挤爆
            VStack(spacing: 12) {
                Button { actions.openSave() } label: {
                    Label(store.saveLabel == nil ? "打开存档" : "换一个存档",
                          systemImage: "archivebox")
                }
                .buttonStyle(ProButtonStyle(background: ink.primary,
                                            foreground: .white,
                                            border: .clear))
                Menu {
                    ImageSourceMenuItems(actions: actions)
                } label: {
                    CapsuleMenuLabel(ink: ink, title: "选择图片",
                                     symbol: "photo",
                                     horizontalPadding: 16)
                }
            }
            if store.saveLabel != nil {
                Label("存档已载入，就差图片了",
                      systemImage: "checkmark.circle.fill")
                    .font(.system(size: UiSize.small).weight(.medium))
                    .foregroundStyle(ink.accent)
            }
        }
        .padding(28)
        .frame(maxWidth: 460)
        .background(ink.panel,
                    in: RoundedRectangle(cornerRadius: 24, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 24, style: .continuous)
            .strokeBorder(ink.secondary.opacity(0.40),
                          style: StrokeStyle(lineWidth: 1.5, dash: [7, 6])))
        .shadow(color: .black.opacity(0.10), radius: 14, y: 5)
        .padding(20)
    }
}
