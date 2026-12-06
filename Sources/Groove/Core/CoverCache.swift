import ImageIO
import UIKit

/// Covers by id and pixel size: memory first, then the disk, then the server. Decoded at the size
/// they are shown, off the main thread, so shelves scroll without reloading or popping in.
/// (Cover URLs carry a fresh auth salt each time, so URLCache could never match them.)
// ponytail: the disk folder is never trimmed; covers are small and tvOS clears Caches when it needs room.
final class CoverCache: @unchecked Sendable {  // NSCache and FileManager are thread-safe
    static let shared = CoverCache()

    private let memory = NSCache<NSString, UIImage>()
    private let folder: URL

    private init() {
        folder = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("covers")
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        memory.countLimit = 500
    }

    /// Already decoded, for drawing a cover in its first frame.
    func cached(_ id: String, pixels: Int) -> UIImage? { memory.object(forKey: Self.key(id, pixels) as NSString) }

    @concurrent
    func image(_ id: String, pixels: Int, client: any MusicServer) async -> UIImage? {
        let key = Self.key(id, pixels)
        if let hit = memory.object(forKey: key as NSString) { return hit }
        let file = folder.appendingPathComponent(key)
        var data = try? Data(contentsOf: file)
        if data == nil {
            guard let (fetched, response) = try? await URLSession.shared.data(from: client.coverURL(id, size: pixels)),
                  (response as? HTTPURLResponse)?.statusCode == 200 else { return nil }
            try? fetched.write(to: file, options: .atomic)
            data = fetched
        }
        guard let data, let image = Self.decode(data, pixels: pixels) else { return nil }
        memory.setObject(image, forKey: key as NSString)
        return image
    }

    private static func key(_ id: String, _ pixels: Int) -> String {
        id.replacingOccurrences(of: "/", with: "_") + "-\(pixels)"
    }

    private static func decode(_ data: Data, pixels: Int) -> UIImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: pixels,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary).map(UIImage.init(cgImage:))
    }
}
