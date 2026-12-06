import Foundation

/// Downloads songs whole into Caches/tracks and hands back the local file, once per song even when
/// asked twice at once. Keeps the most recently used 2 GB.
// ponytail: whole-file download suits a server on the home network; switch to range requests
// (play while downloading) if Groove ever streams over the internet.
actor TrackLoader {
    static let shared = TrackLoader()

    private let folder: URL
    private let limitBytes: Int64
    private var loading: [String: Task<URL, Error>] = [:]

    init(folder: URL? = nil, limitBytes: Int64 = 2 * 1024 * 1024 * 1024) {
        self.folder = folder ?? FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("tracks", isDirectory: true)
        self.limitBytes = limitBytes
        try? FileManager.default.createDirectory(at: self.folder, withIntermediateDirectories: true)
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
        #if DEBUG
        // GROOVE_TEST_OFFLINE: nothing downloads, to try a server that has gone away mid-queue.
        if ProcessInfo.processInfo.environment["GROOVE_TEST_OFFLINE"] != nil { throw SubsonicError.unreachable("(GROOVE_TEST_OFFLINE)") }
        #endif
        let source = client.streamURL(for: song)
        let task = Task { () throws -> URL in
            let (temporary, response) = try await URLSession.shared.download(from: source)
            if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
                try? FileManager.default.removeItem(at: temporary)
                throw SubsonicError.badResponse("The server answered \(http.statusCode) for “\(song.title)”.")
            }
            // A Subsonic server reports a failure (the song is gone, no FLAC transcoder) as words
            // with status 200. Kept, they would be the song's "file" from then on.
            if let type = response.mimeType?.lowercased(), type.hasPrefix("text/") || type.contains("json") || type.contains("xml") {
                try? FileManager.default.removeItem(at: temporary)
                throw SubsonicError.badResponse("The server sent no audio for “\(song.title)”.")
            }
            try? FileManager.default.removeItem(at: url)
            try FileManager.default.moveItem(at: temporary, to: url)
            return url
        }
        loading[song.id] = task
        defer { if loading[song.id] == task { loading[song.id] = nil } }  // not a newer download of the same song
        let file = try await task.value
        evict(keeping: keep.union([song.id]))
        return file
    }

    /// Stops the downloads of songs no longer wanted (skipped past), so the song that is wanted
    /// has the network to itself. Whoever still waits for one gets a cancellation error.
    func cancelDownloads(except wanted: Set<String>) {
        for (id, task) in loading where !wanted.contains(id) {
            task.cancel()
            loading[id] = nil
        }
    }

    /// Forgets a file the decoder couldn't read, so the next try downloads it afresh.
    func discard(_ song: Song) { try? FileManager.default.removeItem(at: path(for: song)) }

    /// Drops the least recently used files until the folder is under the limit.
    private func evict(keeping ids: Set<String>) {
        let keep = Set(ids.map(Self.name))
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
        let ext = appleDecodes(song) ? (song.suffix?.lowercased() ?? "audio") : "flac"
        return folder.appendingPathComponent(Self.name(song.id)).appendingPathExtension(ext)
    }

    /// A song id as a file name: ids of other servers and of several copies carry "~" and "|".
    private static func name(_ id: String) -> String {
        String(id.map { $0.isLetter || $0.isNumber || $0 == "-" ? $0 : "_" })
    }
}
