import Foundation

/// Downloads songs whole into Caches/tracks and hands back the local file, once per song even when
/// asked twice at once. Keeps the most recently used 2 GB.
// ponytail: whole-file download suits a server on the home network; switch to range requests
// (play while downloading) if Groove ever streams over the internet.
actor TrackLoader {
    static let shared = TrackLoader()

    private let folder: URL
    private let limitBytes: Int64 = 2 * 1024 * 1024 * 1024
    private var loading: [String: Task<URL, Error>] = [:]

    init() {
        folder = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("tracks", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    /// The local copy when it is already here.
    func cached(_ song: Song) -> URL? {
        let url = path(for: song)
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    /// The song's file, downloading it if needed. `keep` are songs eviction must leave alone.
    func file(for song: Song, client: any MusicServer, keep: Set<String> = []) async throws -> URL {
        let url = path(for: song)
        if FileManager.default.fileExists(atPath: url.path) {
            try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: url.path)
            return url
        }
        if let running = loading[song.id] { return try await running.value }
        let source = client.streamURL(for: song)
        let task = Task { () throws -> URL in
            let (temporary, response) = try await URLSession.shared.download(from: source)
            if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
                throw SubsonicError.badResponse("The server answered \(http.statusCode) for “\(song.title)”.")
            }
            try? FileManager.default.removeItem(at: url)
            try FileManager.default.moveItem(at: temporary, to: url)
            return url
        }
        loading[song.id] = task
        defer { loading[song.id] = nil }
        let file = try await task.value
        evict(keeping: keep.union([song.id]))
        return file
    }

    /// Drops the least recently used files until the folder is under the limit.
    private func evict(keeping keep: Set<String>) {
        let keys: [URLResourceKey] = [.contentModificationDateKey, .fileSizeKey]
        guard let files = try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: keys) else { return }
        let entries = files.compactMap { url -> (URL, Date, Int64)? in
            guard let values = try? url.resourceValues(forKeys: Set(keys)) else { return nil }
            return (url, values.contentModificationDate ?? .distantPast, Int64(values.fileSize ?? 0))
        }
        var total = entries.reduce(0) { $0 + $1.2 }
        for (url, _, size) in entries.sorted(by: { $0.1 < $1.1 }) where total > limitBytes {
            if keep.contains(url.deletingPathExtension().lastPathComponent) { continue }
            try? FileManager.default.removeItem(at: url)
            total -= size
        }
    }

    /// Caches/tracks/<song id>.<extension>; the extension tells the decoder what the file is.
    private func path(for song: Song) -> URL {
        let safeId = song.id.map { $0.isLetter || $0.isNumber || $0 == "-" ? $0 : "_" }
        let ext = appleDecodes(song) ? (song.suffix?.lowercased() ?? "audio") : "flac"
        return folder.appendingPathComponent(String(safeId)).appendingPathExtension(ext)
    }
}
