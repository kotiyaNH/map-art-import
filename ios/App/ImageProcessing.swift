import Foundation
import CoreGraphics
import ImageIO
import UIKit

/// 图片适配方式，照安卓版 Adapt：裁剪 / 留边 / 拉伸。
enum AdaptMode: Int, CaseIterable {
    case crop = 0
    case fit = 1
    case stretch = 2
    var label: String {
        switch self {
        case .crop: return "裁剪"
        case .fit: return "留边"
        case .stretch: return "拉伸"
        }
    }
}

/// 图片解码、拼图处理、切块。全部照安卓版算法：
/// 解码上限 4096、处理成 w*128 × h*128、平均边色取 16×16 缩略上下边、
/// 切块为每块 65536 字节 RGBA 行优先（半透明反预乘原色后 alpha 压平 255）。
enum ImageProcessing {

    struct ImageError: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    /// 从数据解码图片，长边超过 4096 时降采样（照安卓 decodeBitmap）。
    /// CreateThumbnailWithTransform 同时按 EXIF 方向校正（含镜像）。
    static func decode(data: Data) throws -> CGImage {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else {
            throw ImageError(message: "这张图片读不出来，换一张试试")
        }
        return try thumbnail(from: source)
    }

    /// 从文件解码（不把整个文件读进内存，大图也稳）。
    static func decode(url: URL) throws -> CGImage {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else {
            throw ImageError(message: "这张图片读不出来，换一张试试")
        }
        return try thumbnail(from: source)
    }

    private static func thumbnail(from source: CGImageSource) throws -> CGImage {
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 4096,
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
            throw ImageError(message: "这张图片读不出来，换一张试试")
        }
        return image
    }

    /// 按适配方式把原图处理成 w*128 × h*128。borderColor 仅留边时用（RGB 0-255）。
    static func process(src: CGImage, width w: Int, height h: Int,
                        adapt: AdaptMode, borderColor: (r: UInt8, g: UInt8, b: UInt8)) -> CGImage? {
        let tw = w * 128
        let th = h * 128
        guard let ctx = makeContext(width: tw, height: th) else { return nil }
        // 不预填底色（照安卓透明画布）：半透明像素的 alpha 留到切块时
        // 反预乘还原原色再压平 255；预填黑会把半透明区域压暗，与安卓不一致。
        // 留边模式下面会先填边色，混合结果两边一致。
        ctx.interpolationQuality = .high

        let sw = CGFloat(src.width)
        let sh = CGFloat(src.height)
        let rect: CGRect
        switch adapt {
        case .stretch:
            rect = CGRect(x: 0, y: 0, width: tw, height: th)
        case .crop:
            let scale = max(CGFloat(tw) / sw, CGFloat(th) / sh)
            let dw = sw * scale
            let dh = sh * scale
            rect = CGRect(x: (CGFloat(tw) - dw) / 2, y: (CGFloat(th) - dh) / 2,
                          width: dw, height: dh)
        case .fit:
            ctx.setFillColor(red: CGFloat(borderColor.r) / 255,
                             green: CGFloat(borderColor.g) / 255,
                             blue: CGFloat(borderColor.b) / 255, alpha: 1)
            ctx.fill(CGRect(x: 0, y: 0, width: tw, height: th))
            let scale = min(CGFloat(tw) / sw, CGFloat(th) / sh)
            let dw = sw * scale
            let dh = sh * scale
            rect = CGRect(x: (CGFloat(tw) - dw) / 2, y: (CGFloat(th) - dh) / 2,
                          width: dw, height: dh)
        }
        // 上下翻转坐标系，使图片正向、像素缓冲第 0 行是图片顶部；
        // 翻转后 rect 的 y 即距顶部的距离（上面算的 rect 本就是左上原点坐标）
        ctx.translateBy(x: 0, y: CGFloat(th))
        ctx.scaleBy(x: 1, y: -1)
        ctx.draw(src, in: rect)
        return ctx.makeImage()
    }

    /// 平均边色：缩到 16×16，取上下两边像素平均（照安卓 averageEdgeColor）。
    static func averageEdgeColor(src: CGImage) -> (r: UInt8, g: UInt8, b: UInt8) {
        guard let ctx = makeContext(width: 16, height: 16) else { return (0, 0, 0) }
        ctx.interpolationQuality = .high
        ctx.translateBy(x: 0, y: 16)
        ctx.scaleBy(x: 1, y: -1)
        ctx.draw(src, in: CGRect(x: 0, y: 0, width: 16, height: 16))
        guard let data = ctx.data else { return (0, 0, 0) }
        let px = data.assumingMemoryBound(to: UInt8.self)
        var r = 0, g = 0, b = 0, n = 0
        for x in 0..<16 {
            for y in [0, 15] {
                let i = (y * 16 + x) * 4
                // 上下文是预乘的：半透明像素先反预乘（照安卓 getPixel 的原色）
                let a = Int(px[i + 3])
                if a == 0 {
                    n += 1
                } else if a == 255 {
                    r += Int(px[i]); g += Int(px[i + 1]); b += Int(px[i + 2]); n += 1
                } else {
                    r += min(255, Int(px[i]) * 255 / a)
                    g += min(255, Int(px[i + 1]) * 255 / a)
                    b += min(255, Int(px[i + 2]) * 255 / a)
                    n += 1
                }
            }
        }
        return (UInt8(r / n), UInt8(g / n), UInt8(b / n))
    }

    /// 把处理好的拼图切成 w*h 块，每块 128×128 RGBA（65536 字节，行优先，alpha=255）。
    /// 块顺序行优先（先第一行从左到右），与安卓 tilesOf 一致。
    static func tiles(of processed: CGImage, width w: Int, height h: Int) -> [[UInt8]] {
        let tw = w * 128
        let th = h * 128
        guard let ctx = makeContext(width: tw, height: th) else { return [] }
        ctx.translateBy(x: 0, y: CGFloat(th))
        ctx.scaleBy(x: 1, y: -1)
        ctx.draw(processed, in: CGRect(x: 0, y: 0, width: tw, height: th))
        guard let data = ctx.data else { return [] }
        let px = data.assumingMemoryBound(to: UInt8.self)
        var tiles: [[UInt8]] = []
        tiles.reserveCapacity(w * h)
        for row in 0..<h {
            for col in 0..<w {
                var bytes = [UInt8](repeating: 0, count: 128 * 128 * 4)
                bytes.withUnsafeMutableBufferPointer { dst in
                    let out = dst.baseAddress!
                    for y in 0..<128 {
                        let srcRow = ((row * 128 + y) * tw + col * 128) * 4
                        let dstRow = y * 128 * 4
                        for x in 0..<(128 * 4) {
                            out[dstRow + x] = px[srcRow + x]
                        }
                    }
                    // alpha 压平：半透明像素先反预乘还原原色再把 alpha
                    // 设 255（照安卓 getPixels 原色 + 强制 255）；
                    // 全透明像素 RGB 本就是 0，压平为黑。
                    var i = 0
                    while i < 128 * 128 * 4 {
                        let a = Int(out[i + 3])
                        if a > 0 && a < 255 {
                            out[i] = UInt8(min(255, Int(out[i]) * 255 / a))
                            out[i + 1] = UInt8(min(255, Int(out[i + 1]) * 255 / a))
                            out[i + 2] = UInt8(min(255, Int(out[i + 2]) * 255 / a))
                        }
                        out[i + 3] = 255
                        i += 4
                    }
                }
                tiles.append(bytes)
            }
        }
        return tiles
    }

    /// 预览图：把切块像素按画质拼回整图显示，与真正写入存档的像素逐像素一致。
    /// 量化与引擎 quantize 完全相同：RGB 按掩码截断（5bit &0xF8、4bit &0xF0、
    /// 8bit 不变，无舍入、无还原展开），alpha 压平 255（切块时已压平，这里再钉死）。
    /// 只作用于显示副本；导入仍把未量化 tiles 交给引擎量化，不双重量化。
    static func previewImage(tiles: [[UInt8]], width w: Int, height h: Int,
                             quantBits: Int) -> CGImage? {
        guard tiles.count == w * h else { return nil }
        let tw = w * 128
        let th = h * 128
        let mask: UInt8 = quantBits == 5 ? 0xF8 : quantBits == 4 ? 0xF0 : 0xFF
        var buf = [UInt8](repeating: 0, count: tw * th * 4)
        for row in 0..<h {
            for col in 0..<w {
                let tile = tiles[row * w + col]
                guard tile.count == 128 * 128 * 4 else { return nil }
                for y in 0..<128 {
                    var src = y * 128 * 4
                    var dst = ((row * 128 + y) * tw + col * 128) * 4
                    for _ in 0..<128 {
                        buf[dst] = tile[src] & mask
                        buf[dst + 1] = tile[src + 1] & mask
                        buf[dst + 2] = tile[src + 2] & mask
                        buf[dst + 3] = 255
                        src += 4
                        dst += 4
                    }
                }
            }
        }
        // alpha 全 255，预乘与直通等价，显示像素即 buf 原值；行序左上起与切块一致。
        guard let provider = CGDataProvider(data: Data(buf) as CFData) else { return nil }
        return CGImage(width: tw, height: th, bitsPerComponent: 8, bitsPerPixel: 32,
                       bytesPerRow: tw * 4, space: CGColorSpaceCreateDeviceRGB(),
                       bitmapInfo: CGBitmapInfo(rawValue:
                           CGImageAlphaInfo.premultipliedLast.rawValue
                           | CGBitmapInfo.byteOrder32Big.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: false,
                       intent: .defaultIntent)
    }

    /// 选图后按比例推荐宽高（总块数约 16，照安卓算法）。
    static func recommendedGrid(imageWidth: Int, imageHeight: Int) -> (w: Int, h: Int) {
        guard imageWidth > 0, imageHeight > 0 else { return (4, 4) }
        let aspect = Double(imageWidth) / Double(imageHeight)
        // 先夹到 1...16 再转 Int：极端长宽比下直接 Int(大数) 会溢出崩溃。
        let hh = Int(min(16.0, max(1.0, (16.0 / aspect).squareRoot().rounded())))
        let ww = Int(min(16.0, max(1.0, (Double(hh) * aspect).rounded())))
        return (ww, hh)
    }

    /// RGBA 上下文：byteOrder32Big + premultipliedLast = 内存里 R,G,B,A 顺序。
    private static func makeContext(width: Int, height: Int) -> CGContext? {
        CGContext(data: nil, width: width, height: height,
                  bitsPerComponent: 8, bytesPerRow: width * 4,
                  space: CGColorSpaceCreateDeviceRGB(),
                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
                      | CGBitmapInfo.byteOrder32Big.rawValue)
    }
}
