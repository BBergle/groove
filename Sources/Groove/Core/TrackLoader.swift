import AVFoundation
import os

/// Downloads songs into Caches/tracks and hands back the local file, once per song even when
/// asked twice at once. Keeps the most recently used 2 GB.
///
/// A file is written where it will stay, as it arrives, with an empty "<file>.part" beside it
/// until it is whole. A FLAC can be played from there while the rest downloads (`playable`).
actor TrackLoader {
    static let shared = TrackLoader()

    private let folder: URL
    private let limitBytes: Int64
    private var loading: [String: Loading] = [:]
    /// Downloads that were stopped and are still tidying up: the same song's next download waits
    /// for that, since both write to the one file.
    private var stopping: [String: Task<URL, Error>] = [:]

    private struct Loading {
        let task: Task<URL, Error>
        let growing: Growing
    }

    init(folder: URL? = nil, limitBytes: Int64 = 2 * 1024 * 1024 * 1024) {
        let folder = folder ?? FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("tracks", isDirectory: true)
        self.folder = folder
        self.limitBytes = limitBytes
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        // Downloads cut short when the app last quit: half a file each.
        for marker in (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        where marker.pathExtension == Self.partial {
            try? FileManager.default.removeItem(at: marker.deletingPathExtension())
            try? FileManager.default.removeItem(at: marker)
        }
    }

    /// The local copy when all of it is already here.
    func cached(_ song: Song) -> URL? {
        let url = path(for: song)
        let files = FileManager.default
        return files.fileExists(atPath: url.path) && !files.fileExists(atPath: Self.marker(of: url).path) ? url : nil
    }

    /// The song's whole file, downloading it if needed. `keep` are songs eviction must leave alone.
    func file(for song: Song, client: any MusicServer, keep: Set<String> = []) async throws -> URL {
        if let url = used(song) { return url }
        let download = try start(song, client: client, keep: keep)
        defer { finished(song.id, download.task, keep: keep) }
        return try await download.task.value
    }

    /// The song's file as soon as it can be played. A FLAC plays once its start is here: `growing`
    /// then follows the rest of the download. Anything else, and a FLAC that doesn't know its own
    /// length yet (one the server is transcoding), comes whole, with `growing` nil.
    func playable(_ song: Song, client: any MusicServer, keep: Set<String> = []) async throws -> (url: URL, growing: Growing?) {
        if let url = used(song) { return (url, nil) }
        let download = try start(song, client: client, keep: keep)
        guard appleDecodes(song), song.suffix?.lowercased() == "flac" else {
            defer { finished(song.id, download.task, keep: keep) }
            return (try await download.task.value, nil)
        }
        let url = path(for: song)
        // The tags and the cover come first in the file, a megabyte or several: try at 1 MB, then
        // each time twice as much is here.
        var enough: Int64 = 1 << 20
        while true {
            await download.growing.past(enough)
            if download.growing.ended { return (try await download.task.value, nil) }
            if Self.opens(url, seconds: song.duration) { return (url, download.growing) }
            enough = download.growing.bytes * 2
        }
    }

    /// Stops the downloads of songs no longer wanted (skipped past), so the song that is wanted
    /// has the network to itself. Whoever still waits for one gets a cancellation error.
    func cancelDownloads(except wanted: Set<String>) {
        for (id, download) in loading where !wanted.contains(id) {
            download.task.cancel()
            loading[id] = nil
            stopping[id] = download.task
        }
    }

    /// Forgets a file the decoder couldn't read, so the next try downloads it afresh.
    func discard(_ song: Song) { try? FileManager.default.removeItem(at: path(for: song)) }

    /// The whole file when it is here, marked as just used.
    private func used(_ song: Song) -> URL? {
        guard let url = cached(song) else { return nil }
        try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: url.path)
        return url
    }

    /// The song's download: the one already running, or a new one.
    private func start(_ song: Song, client: any MusicServer, keep: Set<String>) throws -> Loading {
        if let running = loading[song.id] { return running }
        #if DEBUG
        // GROOVE_TEST_OFFLINE: nothing downloads, to try a server that has gone away mid-queue.
        if ProcessInfo.processInfo.environment["GROOVE_TEST_OFFLINE"] != nil { throw SubsonicError.unreachable("(GROOVE_TEST_OFFLINE)") }
        #endif
        let url = path(for: song), source = client.streamURL(for: song), growing = Growing()
        let download = Download(to: url, title: song.title, growing: growing)
        let before = stopping.removeValue(forKey: song.id)
        let task = Task { () throws -> URL in
            _ = await before?.result
            try await download.run(from: source)
            return url
        }
        loading[song.id] = Loading(task: task, growing: growing)
        Task {  // for a caller that left with the file still downloading
            _ = await task.result
            finished(song.id, task, keep: keep)
        }
        return loading[song.id]!
    }

    private func finished(_ id: String, _ task: Task<URL, Error>, keep: Set<String>) {
        if loading[id]?.task == task { loading[id] = nil }  // not a newer download of the same song
        if stopping[id] == task { stopping[id] = nil }
        evict(keeping: keep.union([id]))
    }

    /// Whether what is here of a FLAC already opens and tells the song's full length. One that
    /// doesn't would end where the download stood when it was opened.
    private static func opens(_ url: URL, seconds: Int) -> Bool {
        guard seconds > 0, let file = try? AVAudioFile(forReading: url) else { return false }
        return abs(Double(file.length) / file.fileFormat.sampleRate - Double(seconds)) < 2
    }

    /// Drops the least recently used files until the folder is under the limit.
    private func evict(keeping ids: Set<String>) {
        let keep = Set(ids.map(Self.name))
        let keys: [URLResourceKey] = [.contentModificationDateKey, .fileSizeKey]
        guard let files = try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: keys) else { return }
        let downloading = Set(files.filter { $0.pathExtension == Self.partial }.map { $0.deletingPathExtension().lastPathComponent })
        let entries = files.compactMap { url -> (URL, Date, Int64)? in
            guard url.pathExtension != Self.partial, let values = try? url.resourceValues(forKeys: Set(keys)) else { return nil }
            return (url, values.contentModificationDate ?? .distantPast, Int64(values.fileSize ?? 0))
        }
        var total = entries.reduce(0) { $0 + $1.2 }
        for (url, _, size) in entries.sorted(by: { $0.1 < $1.1 }) where total > limitBytes {
            if keep.contains(url.deletingPathExtension().lastPathComponent) || downloading.contains(url.lastPathComponent) { continue }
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

    private static let partial = "part"
    /// Beside a file while it downloads; gone once the file is whole.
    fileprivate static func marker(of file: URL) -> URL { file.appendingPathExtension(partial) }
}

/// A song's file while it downloads: how much of it is here, and whether the download has ended.
final class Growing: Sendable {
    private struct State {
        var bytes: Int64 = 0
        var ended = false
        var failure: String?
        var waiting: [(past: Int64, call: @Sendable () -> Void)] = []
    }
    private let state = OSAllocatedUnfairLock(uncheckedState: State())

    var bytes: Int64 { state.withLock { $0.bytes } }
    /// The download is over: the file is whole, or `failure` says why it isn't.
    var ended: Bool { state.withLock { $0.ended } }
    var failure: String? { state.withLock { $0.failure } }

    /// Calls back once, when more than `bytes` are here or the download has ended.
    func whenPast(_ bytes: Int64, _ call: @escaping @Sendable () -> Void) {
        let already = state.withLock { state in
            if state.ended || state.bytes > bytes { return true }
            state.waiting.append((bytes, call))
            return false
        }
        if already { call() }
    }

    func whenEnded(_ call: @escaping @Sendable () -> Void) { whenPast(.max, call) }
    func past(_ bytes: Int64) async { await withCheckedContinuation { waiter in whenPast(bytes) { waiter.resume() } } }
    func end() async { await past(.max) }

    func add(_ count: Int) {
        let ready = state.withLock { state in
            state.bytes += Int64(count)
            let ready = state.waiting.filter { state.bytes > $0.past }.map(\.call)
            state.waiting.removeAll { state.bytes > $0.past }
            return ready
        }
        for call in ready { call() }
    }

    func finish(_ failure: String?) {
        let ready = state.withLock { state in
            state.ended = true
            state.failure = failure
            defer { state.waiting = [] }
            return state.waiting.map(\.call)
        }
        for call in ready { call() }
    }
}

/// One download, written to its file as it arrives. URLSession calls it on one queue, in order.
private final class Download: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private let file: URL
    private let title: String
    private let growing: Growing
    private var handle: FileHandle?
    /// Why the answer wasn't kept: the server's own failure, or the disk's.
    private var refusal: String?
    private let waiter = OSAllocatedUnfairLock<CheckedContinuation<Void, Error>?>(uncheckedState: nil)
    private let running = OSAllocatedUnfairLock<URLSessionTask?>(uncheckedState: nil)
    #if DEBUG
    /// GROOVE_TEST_SLOW=<bytes a second> holds downloads back, to try a song that plays faster
    /// than it arrives.
    private let slow = Double(ProcessInfo.processInfo.environment["GROOVE_TEST_SLOW"] ?? "")
    #endif

    init(to file: URL, title: String, growing: Growing) {
        self.file = file
        self.title = title
        self.growing = growing
    }

    /// Returns when the file is whole; throws when it didn't come (and leaves nothing behind).
    func run(from source: URL) async throws {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                waiter.withLock { $0 = continuation }
                let session = URLSession(configuration: .default, delegate: self, delegateQueue: nil)
                let task = session.dataTask(with: source)
                running.withLock { $0 = task }
                task.resume()
                session.finishTasksAndInvalidate()  // the session goes when its one task is done
                if Task.isCancelled { task.cancel() }  // cancelled before there was a task to stop
            }
        } onCancel: {
            self.running.withLock { $0 }?.cancel()
        }
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                    completionHandler: @escaping @Sendable (URLSession.ResponseDisposition) -> Void) {
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            refusal = "The server answered \(http.statusCode) for “\(title)”."
        } else if let type = response.mimeType?.lowercased(), type.hasPrefix("text/") || type.contains("json") || type.contains("xml") {
            // A Subsonic server reports a failure (the song is gone, no FLAC transcoder) as words
            // with status 200. Kept, they would be the song's "file" from then on.
            refusal = "The server sent no audio for “\(title)”."
        } else {
            FileManager.default.createFile(atPath: TrackLoader.marker(of: file).path, contents: nil)
            FileManager.default.createFile(atPath: file.path, contents: nil)
            handle = try? FileHandle(forWritingTo: file)
            if handle == nil { refusal = "Couldn't save “\(title)”." }
        }
        completionHandler(refusal == nil ? .allow : .cancel)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        #if DEBUG
        if let slow, slow > 0 {
            // A piece at a time: URLSession hands over all that came while this was asleep at once.
            for start in stride(from: data.startIndex, to: data.endIndex, by: 65_536) where dataTask.state == .running {
                let piece = data[start..<min(start + 65_536, data.endIndex)]
                Thread.sleep(forTimeInterval: Double(piece.count) / slow)
                save(piece, dataTask)
            }
            return
        }
        #endif
        save(data, dataTask)
    }

    private func save(_ data: Data, _ dataTask: URLSessionDataTask) {
        do {
            try handle?.write(contentsOf: data)
        } catch {
            refusal = "Couldn't save “\(title)”: \(error.localizedDescription)"
            return dataTask.cancel()
        }
        growing.add(data.count)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        try? handle?.close()
        if refusal != nil || error != nil { try? FileManager.default.removeItem(at: file) }
        try? FileManager.default.removeItem(at: TrackLoader.marker(of: file))
        growing.finish(refusal ?? error.map { "“\(title)” stopped downloading: \($0.localizedDescription)" })
        let waiter = waiter.withLock { waiter in
            defer { waiter = nil }
            return waiter
        }
        if let refusal {
            waiter?.resume(throwing: SubsonicError.badResponse(refusal))
        } else if let error {
            waiter?.resume(throwing: error)
        } else {
            waiter?.resume()
        }
    }
}
