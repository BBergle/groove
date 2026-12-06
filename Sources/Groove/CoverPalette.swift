import CoreGraphics
import SwiftUI

/// Four colors from a cover for the Now Playing background, as vivid as the cover allows.
@MainActor
enum CoverPalette {
    private static var cache: [String: [Color]] = [:]

    /// How many colors the background uses.
    nonisolated static let count = 6
    /// How a background takes on a new cover's colors: slowly, so a new song's colors seep in
    /// rather than switch. (The owner asked for slower than the first 1.2 s.)
    static let fade = Animation.easeInOut(duration: 3.5)
    static let quiet: [Color] = [0.16, 0.1, 0.22, 0.05, 0.13, 0.19].map { Color(white: $0) }

    static func colors(_ coverId: String, client: any MusicServer) async -> [Color] {
        if let known = cache[coverId] { return known }
        // The small cover the lists show, from the cover cache: usually no request at all.
        guard let image = await CoverCache.shared.image(coverId, pixels: 200, client: client)?.cgImage,
              let colors = pick(image) else { return quiet }  // not remembered: the cover may come next time
        cache[coverId] = colors
        return colors
    }

    /// The cover's strongest colors, most of the picture first: pixels are grouped by hue and each
    /// counts by how vivid it is, so a red title on black gives red, not a muddy average. A cover
    /// with fewer than `count` vivid hues fills up with the averages of its sixths (three across,
    /// two down), so a plain cover gives soft shades of itself rather than anything new.
    nonisolated static func pick(_ image: CGImage) -> [Color]? {
        let side = 36  // divides into thirds and halves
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
        let vivid = bins.filter { $0.weight > total * 0.05 }.sorted { $0.weight > $1.weight }.prefix(count)
            .map { richer($0.r / $0.weight, $0.g / $0.weight, $0.b / $0.weight) }

        let w = side / 3, h = side / 2
        let sixths = [(0, 0), (w, 0), (2 * w, 0), (0, h), (w, h), (2 * w, h)].map { x0, y0 in
            var r = 0.0, g = 0.0, b = 0.0
            for y in y0..<(y0 + h) {
                for x in x0..<(x0 + w) {
                    let p = pixel(x, y)
                    r += p.0; g += p.1; b += p.2
                }
            }
            let n = Double(w * h)
            return richer(r / n, g / n, b / n)
        }
        return Array((vivid + sixths).prefix(count))
    }

    /// Saturated, and bright enough to glow but no brighter than 75% so white text still reads.
    nonisolated private static func richer(_ r: Double, _ g: Double, _ b: Double) -> Color {
        var hue: CGFloat = 0, saturation: CGFloat = 0, brightness: CGFloat = 0, alpha: CGFloat = 0
        UIColor(red: r, green: g, blue: b, alpha: 1).getHue(&hue, saturation: &saturation, brightness: &brightness, alpha: &alpha)
        let boosted = min(1, saturation * 1.4)
        return Color(hue: hue, saturation: boosted, brightness: min(0.75, brightness * (boosted > 0.3 ? 1.3 : 1)))
    }
}
