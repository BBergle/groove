import ImageIO
import UIKit

/// Covers by id and pixel size: memory first, then the disk, then the server. Decoded at the size
/// they are shown, off the main thread, so shelves scroll without reloading or popping in.
/// (Cover URLs carry a fresh auth salt each time, so URLCache could never match them.)
// ponytail: the disk folder is only emptied by Settings → Cache → Clear Cache, never trimmed:
// covers are small (a whole library's is a few hundred MB), and the songs' share of the cache
// shrinks by what they take. Trim by last use here if covers ever come near the cache size.
final class CoverCache: @unchecked Sendable {  // NSCache and FileManager are thread-safe
    static let shared = CoverCache()

    private let memory = NSCache<NSString, UIImage>()
    private let folder: URL

    private init() {
        folder = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("covers")
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        memory.countLimit = 500
        // Decoded covers are big (4 MB at 1000 pixels): a long scroll through the library must not
        // hold a gigabyte of them while music plays.
        memory.totalCostLimit = 300 * 1024 * 1024
    }

    /// The bytes of covers saved on the device.
    var diskBytes: Int64 { FileManager.default.bytes(in: folder) }

    /// Deletes the saved covers. Those in memory stay, so nothing on screen blinks.
    func clearDisk() {
        for file in (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? [] {
            try? FileManager.default.removeItem(at: file)
        }
    }

    /// Already decoded, for drawing a cover in its first frame.
    func cached(_ id: String, pixels: Int) -> UIImage? { memory.object(forKey: Self.key(id, pixels) as NSString) }

    @concurrent
    func image(_ id: String, pixels: Int, client: any MusicServer) async -> UIImage? {
        let key = Self.key(id, pixels)
        if let hit = memory.object(forKey: key as NSString) { return hit }
        let file = folder.appendingPathComponent(key)
        let saved = try? Data(contentsOf: file)
        var data = saved
        if data == nil {
            guard let (fetched, response) = try? await URLSession.shared.data(from: client.coverURL(id, size: pixels)),
                  (response as? HTTPURLResponse)?.statusCode == 200 else { return nil }
            data = fetched
        }
        // Only a picture is kept: a server's error message saved here would be the cover for good.
        guard let data, let image = Self.decode(data, pixels: pixels) else {
            if saved != nil { try? FileManager.default.removeItem(at: file) }
            return nil
        }
        if saved == nil { try? data.write(to: file, options: .atomic) }
        memory.setObject(image, forKey: key as NSString, cost: (image.cgImage?.bytesPerRow ?? 0) * (image.cgImage?.height ?? 0))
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
