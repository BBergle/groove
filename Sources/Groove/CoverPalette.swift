import CoreGraphics
import ImageIO
import SwiftUI

/// Four colors from a cover, for the Now Playing background: the average of each quarter of the
/// picture, made a little richer and darker so white text stays readable on top.
@MainActor
enum CoverPalette {
    private static var cache: [String: [Color]] = [:]

    static let quiet: [Color] = [Color(white: 0.16), Color(white: 0.1), Color(white: 0.22), Color(white: 0.05)]

    static func colors(_ coverId: String, client: SubsonicClient) async -> [Color] {
        if let known = cache[coverId] { return known }
        let url = client.coverURL(coverId, size: 300)
        let found = await Task.detached { () -> [Color]? in
            guard let (data, _) = try? await URLSession.shared.data(from: url),
                  let source = CGImageSourceCreateWithData(data as CFData, nil),
                  let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return nil }
            return quarters(image)
        }.value
        let colors = found ?? quiet
        cache[coverId] = colors
        return colors
    }

    /// Top-left, top-right, bottom-left, bottom-right averages of the picture drawn at 32 x 32.
    nonisolated private static func quarters(_ image: CGImage) -> [Color]? {
        let side = 32
        var bytes = [UInt8](repeating: 0, count: side * side * 4)
        let drawn = bytes.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(data: buffer.baseAddress, width: side, height: side, bitsPerComponent: 8,
                                          bytesPerRow: side * 4, space: CGColorSpaceCreateDeviceRGB(),
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            context.interpolationQuality = .medium
            context.draw(image, in: CGRect(x: 0, y: 0, width: side, height: side))
            return true
        }
        guard drawn else { return nil }
        let half = side / 2
        return [(0, 0), (half, 0), (0, half), (half, half)].map { x0, y0 in
            var r = 0.0, g = 0.0, b = 0.0
            for y in y0..<(y0 + half) {
                for x in x0..<(x0 + half) {
                    let i = (y * side + x) * 4
                    r += Double(bytes[i]); g += Double(bytes[i + 1]); b += Double(bytes[i + 2])
                }
            }
            let n = Double(half * half) * 255
            return richer(r / n, g / n, b / n)
        }
    }

    /// More saturated and no brighter than 60%, so the wash reads as color, not as gray or glare.
    nonisolated private static func richer(_ r: Double, _ g: Double, _ b: Double) -> Color {
        var hue: CGFloat = 0, saturation: CGFloat = 0, brightness: CGFloat = 0, alpha: CGFloat = 0
        UIColor(red: r, green: g, blue: b, alpha: 1).getHue(&hue, saturation: &saturation, brightness: &brightness, alpha: &alpha)
        return Color(hue: hue, saturation: min(1, saturation * 1.3), brightness: min(0.6, brightness))
    }
}
