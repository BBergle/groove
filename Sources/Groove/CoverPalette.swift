import CoreGraphics
import ImageIO
import SwiftUI

/// Four colors from a cover for the Now Playing background, as vivid as the cover allows.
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
            return pick(image)
        }.value
        let colors = found ?? quiet
        cache[coverId] = colors
        return colors
    }

    /// The cover's strongest colors, most of the picture first: pixels are grouped by hue and each
    /// counts by how vivid it is, so a red title on black gives red, not a muddy average. A cover
    /// with fewer than four vivid hues fills up with its quarter averages (top-left, top-right,
    /// bottom-left, bottom-right).
    nonisolated static func pick(_ image: CGImage) -> [Color]? {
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
        func pixel(_ x: Int, _ y: Int) -> (Double, Double, Double) {
            let i = (y * side + x) * 4
            return (Double(bytes[i]) / 255, Double(bytes[i + 1]) / 255, Double(bytes[i + 2]) / 255)
        }

        var bins = [(weight: Double, r: Double, g: Double, b: Double)](repeating: (0, 0, 0, 0), count: 12)
        for y in 0..<side {
            for x in 0..<side {
                let (r, g, b) = pixel(x, y)
                var hue: CGFloat = 0, saturation: CGFloat = 0, brightness: CGFloat = 0, alpha: CGFloat = 0
                UIColor(red: r, green: g, blue: b, alpha: 1).getHue(&hue, saturation: &saturation, brightness: &brightness, alpha: &alpha)
                let weight = saturation * brightness
                guard weight > 0.12 else { continue }
                let bin = Int(hue * 12) % 12
                bins[bin].weight += weight
                bins[bin].r += r * weight; bins[bin].g += g * weight; bins[bin].b += b * weight
            }
        }
        let total = bins.reduce(0) { $0 + $1.weight }
        let vivid = bins.filter { $0.weight > total * 0.05 }.sorted { $0.weight > $1.weight }.prefix(4)
            .map { richer($0.r / $0.weight, $0.g / $0.weight, $0.b / $0.weight) }

        let half = side / 2
        let quarters = [(0, 0), (half, 0), (0, half), (half, half)].map { x0, y0 in
            var r = 0.0, g = 0.0, b = 0.0
            for y in y0..<(y0 + half) {
                for x in x0..<(x0 + half) {
                    let p = pixel(x, y)
                    r += p.0; g += p.1; b += p.2
                }
            }
            let n = Double(half * half)
            return richer(r / n, g / n, b / n)
        }
        return Array((vivid + quarters).prefix(4))
    }

    /// Saturated, and bright enough to glow but no brighter than 75% so white text still reads.
    nonisolated private static func richer(_ r: Double, _ g: Double, _ b: Double) -> Color {
        var hue: CGFloat = 0, saturation: CGFloat = 0, brightness: CGFloat = 0, alpha: CGFloat = 0
        UIColor(red: r, green: g, blue: b, alpha: 1).getHue(&hue, saturation: &saturation, brightness: &brightness, alpha: &alpha)
        let boosted = min(1, saturation * 1.4)
        return Color(hue: hue, saturation: boosted, brightness: min(0.75, brightness * (boosted > 0.3 ? 1.3 : 1)))
    }
}
