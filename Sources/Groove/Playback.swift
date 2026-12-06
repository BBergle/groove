import AVFoundation
import MediaPlayer
import Observation
import UIKit

/// One place in the play queue. The same song can be queued twice; each place has its own id.
struct QueueEntry: Identifiable, Hashable, Sendable {
    let id: UUID
    let song: Song

    init(_ song: Song) {
        id = UUID()
        self.song = song
    }
}

/// The queue and everything around Groove's audio engine: downloading the track playing and the
/// one after it, following the engine across track joins, scrobbling, the Siri Remote and
/// Control Center, and calls or other apps taking the sound.
@MainActor @Observable
final class Playback {
    /// Changes as servers are added or hidden; what's queued keeps playing (ids name their server).
    var client: (any MusicServer)?

    private(set) var queue: [QueueEntry] = []
    private(set) var index = 0
    /// The entry just handed to the engine by a skip or a pick. Until the engine reports it, its
    /// position is still the old track's, and following that put the old title back for a moment.
    private var starting: QueueEntry.ID?
    private(set) var isPlaying = false
    /// The track playing is still downloading.
    private(set) var isLoading = false
    private(set) var positionMs = 0
    private(set) var error: String?
    /// The song has been silent for a moment while its file downloads (before it starts, or
    /// because it plays faster than it arrives). Now Playing says so.
    private(set) var isWaiting = false
    @ObservationIgnored private var waitingSince: Date?
    /// The sound path as the engine set it up for the track playing.
    private(set) var audio = AudioDetails()

    var current: Song? { queue.indices.contains(index) ? queue[index].song : nil }
    var currentEntry: QueueEntry? { queue.indices.contains(index) ? queue[index] : nil }
    var upNext: [QueueEntry] { queue.indices.contains(index) ? Array(queue[(index + 1)...]) : [] }
    var durationMs: Int { (current?.duration ?? 0) * 1000 }

    /// Seconds to blend one album's song into another's; 0 joins every song gaplessly. Songs of
    /// the same album always join gaplessly, the way the album was made.
    var crossfadeSeconds: Int = UserDefaults.standard.integer(forKey: "crossfade.seconds") {
        didSet {
            UserDefaults.standard.set(crossfadeSeconds, forKey: "crossfade.seconds")
            sendNext()
        }
    }
    /// How many upcoming songs to have downloaded (whole) before they play. Settings.
    var downloadAhead: Int = max(1, UserDefaults.standard.integer(forKey: "download.ahead")) {
        didSet {
            UserDefaults.standard.set(downloadAhead, forKey: "download.ahead")
            sendNext()
        }
    }

    /// Upcoming songs in a random order (the song playing stays put); off puts the order back.
    private(set) var shuffle = false
    var repeatMode = RepeatMode.off { didSet { sendNext() } }
    enum RepeatMode: Hashable { case off, all, one }

    var elapsed: Double { Double(positionMs) / 1000 }
    var duration: Double { Double(durationMs) / 1000 }

    @ObservationIgnored private let engine = AudioEngine()
    @ObservationIgnored private var ticker: Timer?
    @ObservationIgnored private var observers: [NSObjectProtocol] = []
    /// Whether the listener wants sound (play pressed), whatever the engine is doing right now.
    /// Now Playing shows its controls when this turns off, not when the engine merely pauses
    /// between songs.
    private(set) var wantsPlay = false
    @ObservationIgnored private var loadToken = UUID()
    @ObservationIgnored private var scrobbled: UUID?
    @ObservationIgnored private var nowPlayingSent: UUID?
    @ObservationIgnored private var artwork: (id: String, art: MPMediaItemArtwork)?
    /// The cover last asked for, so each is fetched once however often `publish` runs.
    @ObservationIgnored private var artworkAsked: String?
    /// When `error` was set: it clears itself once music has played for a while again.
    @ObservationIgnored private var errorAt = Date.distantPast
    /// Songs in a row that wouldn't play. A few are skipped; after that the server is likely gone.
    @ObservationIgnored private var failures = 0
    /// Where the first of them is in the queue: playback stops there.
    @ObservationIgnored private var failedAt = 0
    /// A call or another app paused the music; it resumes when they are done.
    @ObservationIgnored private var interrupted = false
    @ObservationIgnored private var ticks = 0
    /// The queue's order before shuffling, to put back.
    @ObservationIgnored private var unshuffled: [QueueEntry]?
    /// Repeat one: the song playing again, under a fresh entry so the engine sees a new track.
    @ObservationIgnored private var again: QueueEntry?
    @ObservationIgnored private var downloading: Task<Void, Never>?

    init() {
        AudioSession.configure()
        engine.onEnded = { [weak self] in self?.ended() }
        engine.onFailure = { [weak self] entry, message, file in self?.failed(entry, message, unreadable: file) }
        wireRemote(MPRemoteCommandCenter.shared())
        watchSession()
        ticker = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
    }

    // MARK: Transport

    /// Goes up each time a new queue starts playing; the app shows Now Playing when it does.
    private(set) var queueStarts = 0

    func setQueue(_ songs: [Song], startIndex: Int = 0) {
        guard songs.indices.contains(startIndex) else { return }
        var entries = songs.map(QueueEntry.init)
        var at = startIndex
        if shuffle {  // the song picked first, the rest mixed
            unshuffled = entries
            let first = entries.remove(at: startIndex)
            entries = [first] + entries.shuffled()
            at = 0
        }
        queue = entries
        queueStarts += 1
        wantsPlay = true
        start(at: at)
    }

    func toggleShuffle() {
        if let original = unshuffled {
            // ponytail: songs added while shuffled go to the end when the order comes back.
            let kept = original.filter(queue.contains), added = queue.filter { !original.contains($0) }
            let playing = currentEntry
            queue = kept + added
            index = playing.flatMap(queue.firstIndex) ?? 0
            unshuffled = nil
        } else if !queue.isEmpty {
            unshuffled = queue
            queue = Array(queue[...index]) + queue[(index + 1)...].shuffled()
        }
        shuffle.toggle()
        sendNext()
    }


    func play() {
        guard current != nil else { return }
        wantsPlay = true
        if engine.hasEnded || !engine.hasTrack {
            start(at: index, seconds: engine.hasEnded ? 0 : elapsed)
        } else {
            engine.resume()
        }
        publish()
    }

    func pause() {
        wantsPlay = false
        engine.pause()
        isPlaying = false
        publish()
    }

    func toggle() { wantsPlay ? pause() : play() }

    func next() {
        if index + 1 < queue.count { start(at: index + 1) } else if repeatMode == .all { start(at: 0) }
    }

    /// Back to the start of the song, or to the one before when near its start.
    func previous() {
        if elapsed > 3 || index == 0 { seek(to: 0) } else { start(at: index - 1) }
    }

    func seek(to seconds: Double) {
        guard current != nil else { return }
        start(at: index, seconds: min(max(0, seconds), max(duration - 1, 0)))
    }

    func skip(by seconds: Double) { seek(to: elapsed + seconds) }

    func jump(to entry: QueueEntry) {
        guard let at = queue.firstIndex(of: entry) else { return }
        wantsPlay = true
        start(at: at)
    }

    func stop() {
        loadToken = UUID()
        engine.stop()
        queue = []
        index = 0
        positionMs = 0
        unshuffled = nil
        again = nil
        starting = nil
        wantsPlay = false
        isPlaying = false
        isLoading = false
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
    }

    /// A queue of songs like `song`, starting with it; a random mix when the server knows none.
    func startStation(from song: Song) {
        guard let client else { return }
        setQueue([song])
        Task {
            var similar = (try? await client.similarSongs(song.id)) ?? []
            if similar.isEmpty { similar = (try? await client.randomSongs(count: 50)) ?? [] }
            let fresh = similar.filter { $0.id != song.id }
            guard currentEntry?.song.id == song.id, queue.count == 1, !fresh.isEmpty else { return }
            playLater(fresh)
        }
    }

    /// The whole library, shuffled.
    /// `only`: the artists to keep to (your library), or nil for the whole server.
    /// Shuffles your library: songs by artists you hid stay out unless you liked them.
    func shuffleLibrary(hiding hidden: Set<String> = []) {
        guard let client else { return }
        Task {
            var songs = (try? await client.randomSongs(count: hidden.isEmpty ? 200 : 500)) ?? []
            songs = Array(songs.filter { $0.isStarred || MyLibrary.includes($0.artistId, hidden: hidden) }.prefix(200))
            if !songs.isEmpty { setQueue(songs) }
        }
    }

    // MARK: Up Next

    func playNext(_ songs: [Song]) { insert(songs, at: index + 1) }
    func playLater(_ songs: [Song]) { insert(songs, at: queue.count) }

    func remove(_ entry: QueueEntry) {
        guard let at = queue.firstIndex(of: entry), at != index else { return }
        queue.remove(at: at)
        if at < index { index -= 1 }
        sendNext()
    }

    /// Moves an upcoming entry one place earlier (-1) or later (+1), staying after the song playing.
    func move(_ entry: QueueEntry, by step: Int) {
        guard let at = queue.firstIndex(of: entry), at > index else { return }
        let to = at + step
        guard to > index, to < queue.count else { return }
        queue.swapAt(at, to)
        sendNext()
    }

    /// Moves an upcoming entry to right after the song playing.
    func moveToNext(_ entry: QueueEntry) {
        guard let at = queue.firstIndex(of: entry), at > index + 1 else { return }
        queue.insert(queue.remove(at: at), at: index + 1)
        sendNext()
    }

    private func insert(_ songs: [Song], at position: Int) {
        guard !songs.isEmpty else { return }
        if queue.isEmpty {
            setQueue(songs)
            return
        }
        queue.insert(contentsOf: songs.map(QueueEntry.init), at: min(position, queue.count))
        sendNext()
    }

    // MARK: Engine

    /// Downloads the entry at `position` (if needed) and plays it from `seconds`.
    /// `afterFailure`: going on past a song that wouldn't play, which keeps its message up.
    private func start(at position: Int, seconds: Double = 0, afterFailure: Bool = false) {
        guard let client, queue.indices.contains(position) else { return }
        let entry = queue[position]
        index = position
        positionMs = Int(seconds * 1000)
        if !afterFailure {
            error = nil
            failures = 0
        }
        isLoading = true
        let token = UUID()
        loadToken = token
        publish()
        let wanted = keepIds
        downloading?.cancel()  // the old song's download-ahead
        Task {
            do {
                // Skipping through songs must not leave each one downloading behind this one.
                await TrackLoader.shared.cancelDownloads(except: wanted)
                guard loadToken == token else { return }  // skipped past already: download nothing
                // Not downloaded yet: the old song goes quiet now rather than playing on under
                // the new one's title until the file is here.
                if await TrackLoader.shared.cached(entry.song) == nil, loadToken == token { engine.stop() }
                let (url, growing) = try await TrackLoader.shared.playable(entry.song, client: client, keep: keepIds)
                guard loadToken == token else { return }
                isLoading = false
                starting = entry.id
                engine.start(TrackFile(entry: entry.id, url: url, growing: growing), at: seconds, next: .pending, play: wantsPlay)
                announce(entry)
                // The song playing has the network to itself until all of it is here.
                await growing?.end()
                guard loadToken == token else { return }
                sendNext()
            } catch {
                guard loadToken == token else { return }
                failed(entry.id, error.localizedDescription)
            }
        }
    }

    /// Tells the engine what follows the song playing, downloading it first if needed.
    private func sendNext() {
        guard let client, let entry = currentEntry, !isLoading else { return }
        guard let following = following() else {
            engine.setNext(.none, after: entry.id)
            return
        }
        let keep = keepIds
        prefetch(keep: keep)
        if let cover = following.song.coverArt {  // so Now Playing has the next cover at once
            Task { _ = await CoverCache.shared.image(cover, pixels: 1000, client: client) }
        }
        Task {
            #if DEBUG
            // GROOVE_TEST_SLOW_NEXT holds the next track back, to try running dry between tracks.
            if let delay = Double(ProcessInfo.processInfo.environment["GROOVE_TEST_SLOW_NEXT"] ?? "") {
                engine.setNext(.pending, after: entry.id)
                try? await Task.sleep(for: .seconds(delay))
            }
            #endif
            if let url = await TrackLoader.shared.cached(following.song) {
                engine.setNext(join(into: following, url: url), after: entry.id)
                return
            }
            engine.setNext(.pending, after: entry.id)
            do {
                let url = try await TrackLoader.shared.file(for: following.song, client: client, keep: keep)
                guard currentEntry == entry, following == self.following() else { return }
                engine.setNext(join(into: following, url: url), after: entry.id)
            } catch {
                guard currentEntry == entry, following == self.following() else { return }
                // Its file didn't come. Left waiting, the engine would sit in silence after this
                // song for good: let the song end instead; `ended` then goes on through the queue.
                self.error = error.localizedDescription
                errorAt = Date()
                engine.setNext(.none, after: entry.id)
            }
        }
    }

    /// What plays after the song playing: the next in the queue, or with repeat on, the first
    /// again (all) or this one again (one, or all with a single song).
    private func following() -> QueueEntry? {
        guard let current = currentEntry else { return nil }
        if repeatMode == .one || (repeatMode == .all && queue.count == 1) {
            if again?.song.id != current.song.id { again = QueueEntry(current.song) }
            return again
        }
        return queue[safe: index + 1] ?? (repeatMode == .all ? queue.first : nil)
    }

    /// How the song playing hands over to `following`: a crossfade between different albums when
    /// it is on, otherwise a gapless join.
    private func join(into following: QueueEntry, url: URL) -> NextTrack {
        let track = TrackFile(entry: following.id, url: url)
        var seconds = Double(crossfadeSeconds)
        var sameAlbum = following.song.albumId != nil && following.song.albumId == current?.albumId
        #if DEBUG
        // GROOVE_TEST_CROSSFADE=<seconds> blends every join, albums included, to try crossfades.
        if let forced = Double(ProcessInfo.processInfo.environment["GROOVE_TEST_CROSSFADE"] ?? "") {
            seconds = forced
            sameAlbum = false
        }
        #endif
        return seconds > 0 && !sameAlbum ? .crossfade(track, seconds: seconds) : .ready(track)
    }

    /// The songs after the next one, as many as Download Ahead says, one after another.
    private var upcoming: [Song] {
        guard downloadAhead > 1, queue.indices.contains(index + 2) else { return [] }
        return Array(queue[(index + 2)..<min(queue.count, index + 1 + downloadAhead)]).map(\.song)
    }

    private func prefetch(keep: Set<String>) {
        downloading?.cancel()
        guard let client else { return }
        let songs = upcoming
        downloading = Task {
            for song in songs where !Task.isCancelled {
                _ = try? await TrackLoader.shared.file(for: song, client: client, keep: keep)
            }
        }
    }

    /// The songs eviction must not delete: the one playing, the next, and those downloaded ahead.
    // ponytail: with many hi-res songs ahead the cache can run past its 2 GB until they play.
    var keepIds: Set<String> {
        Set(([queue[safe: index], queue[safe: index + 1], repeatMode == .all ? queue.first : nil].compactMap { $0?.song })
            .map(\.id) + upcoming.map(\.id))
    }

    /// Follows the engine: position, play state, and the join into the next track.
    private func tick() {
        isPlaying = engine.isPlaying && wantsPlay && !engine.hasEnded
        // Said only after a second and a half: most songs are here before anyone could read it.
        if wantsPlay, error == nil, isLoading || engine.isHolding {
            if let since = waitingSince {
                if !isWaiting, Date().timeIntervalSince(since) > 1.5 { isWaiting = true }
            } else {
                waitingSince = Date()
            }
        } else {
            waitingSince = nil
            if isWaiting { isWaiting = false }
        }
        // After the last track the player's clock runs on over silence: hold the position at the end.
        guard !isLoading, !engine.hasEnded, let position = engine.position() else { return }
        if let starting {
            guard position.entry == starting else { return }  // the engine is still on the old track
            self.starting = nil
            failures = 0
        }
        if error != nil, isPlaying, Date().timeIntervalSince(errorAt) > 10 { error = nil }
        if position.entry != currentEntry?.id, let at = queue.firstIndex(where: { $0.id == position.entry }) {
            // The engine has carried on into the next track.
            index = at
            announce(queue[at])
            sendNext()
        } else if let repeated = again, position.entry == repeated.id {
            // Repeat one came round: the fresh entry takes the song's place in the queue.
            queue[index] = repeated
            again = nil
            announce(repeated)
            sendNext()
        }
        positionMs = Int(position.seconds * 1000)
        if ticks % 5 == 0, audio != engine.details { audio = engine.details }
        // A play counts once half the song, or four minutes, has been heard (Last.fm's rule).
        if let entry = currentEntry, scrobbled != entry.id, durationMs > 30_000,
           positionMs >= min(durationMs / 2, 240_000) {
            scrobbled = entry.id
            scrobble(entry.song, submission: true)
        }
        ticks += 1
        if ticks % 10 == 0 { publish() }
    }

    /// A new track is playing: tell the server and Control Center, and show its sound path.
    private func announce(_ entry: QueueEntry) {
        audio = engine.details
        if nowPlayingSent != entry.id {
            nowPlayingSent = entry.id
            scrobble(entry.song, submission: false)
        }
        publish()
    }

    private func ended() {
        // Stale: a skip or a jump came in the song's last moment, and something new is loading or
        // has started since the engine ran out. Acting on it would skip a song or stop the music.
        guard !isLoading, starting == nil, engine.hasEnded else { return }
        // The engine ran out with songs still queued: the next one's file never came, or it was
        // queued in this song's last moment. Go on the slow way, which says what went wrong.
        if wantsPlay, let next = following() {
            return start(at: queue.firstIndex(of: next) ?? index, afterFailure: error != nil)
        }
        wantsPlay = false
        isPlaying = false
        positionMs = durationMs
        publish()
    }

    /// `unreadable`: the engine couldn't read the file, so it is dropped and downloaded afresh next time.
    private func failed(_ entry: UUID, _ message: String, unreadable: Bool = false) {
        error = message
        errorAt = Date()
        if unreadable, let song = ([again].compactMap { $0 } + queue).first(where: { $0.id == entry })?.song {
            Task { await TrackLoader.shared.discard(song) }
        }
        guard entry == currentEntry?.id else { return }
        isLoading = false
        if failures == 0 { failedAt = index }
        failures += 1
        // A song that can't be played is skipped. Three in a row and the server is likely gone:
        // stop at the first of them, where Play tries again, rather than run through the whole queue.
        if failures < 3, index + 1 < queue.count {
            start(at: index + 1, afterFailure: true)
        } else {
            index = min(failedAt, index)
            positionMs = 0
            wantsPlay = false
            isPlaying = false
            engine.stop()
            publish()
        }
    }

    private func scrobble(_ song: Song, submission: Bool) {
        guard let client else { return }
        #if DEBUG
        // Scripted simulator runs (GROOVE_TEST_*) must not add plays to the listener's history.
        if ProcessInfo.processInfo.environment.keys.contains(where: { $0.hasPrefix("GROOVE_TEST_") }) { return }
        #endif
        Task { try? await client.scrobble(song.id, submission: submission, at: Date()) }
    }

    /// Other apps, calls and alerts taking the sound, and the receiver going away.
    private func watchSession() {
        let center = NotificationCenter.default
        observers.append(center.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) { [weak self] note in
            let type = (note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt).flatMap(AVAudioSession.InterruptionType.init)
            let options = (note.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt).map(AVAudioSession.InterruptionOptions.init)
            MainActor.assumeIsolated {
                guard let self else { return }
                // Paused for real, not just the engine: an interruption may never report its end,
                // and the play/pause button must then mean Play.
                switch type {
                case .began:
                    self.interrupted = self.wantsPlay
                    self.pause()
                case .ended:
                    if self.interrupted, options?.contains(.shouldResume) == true { self.play() }
                    self.interrupted = false
                default: break
                }
            }
        })
        observers.append(center.addObserver(forName: AVAudioSession.routeChangeNotification, object: nil, queue: .main) { [weak self] note in
            let reason = (note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt).flatMap(AVAudioSession.RouteChangeReason.init)
            MainActor.assumeIsolated {
                if reason == .oldDeviceUnavailable { self?.pause() }
            }
        })
    }

    // MARK: Now playing and the remote

    private func publish() {
        let center = MPNowPlayingInfoCenter.default()
        guard let song = current else { center.nowPlayingInfo = nil; return }
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: song.title,
            MPMediaItemPropertyPlaybackDuration: duration,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: elapsed,
            MPNowPlayingInfoPropertyPlaybackRate: isPlaying ? 1.0 : 0.0,
            MPNowPlayingInfoPropertyDefaultPlaybackRate: 1.0,
            MPNowPlayingInfoPropertyMediaType: MPNowPlayingInfoMediaType.audio.rawValue,
            MPNowPlayingInfoPropertyPlaybackQueueIndex: index,
            MPNowPlayingInfoPropertyPlaybackQueueCount: queue.count,
        ]
        if let artist = song.displayArtist ?? song.artist { info[MPMediaItemPropertyArtist] = artist }
        if let album = song.album { info[MPMediaItemPropertyAlbumTitle] = album }
        if let cover = song.coverArt {
            if artwork?.id == cover { info[MPMediaItemPropertyArtwork] = artwork?.art } else { loadArtwork(cover) }
        }
        center.nowPlayingInfo = info
    }

    private func loadArtwork(_ cover: String) {
        guard let client, artworkAsked != cover else { return }
        artworkAsked = cover
        Task {
            // The size Now Playing shows, so this is the picture already in the cache.
            guard let image = await CoverCache.shared.image(cover, pixels: 1000, client: client),
                  artworkAsked == cover else { return }  // not a slow cover of a song skipped past
            artwork = (cover, Self.artwork(image))
            publish()
        }
    }

    /// MediaPlayer asks for the picture on its own queue, so the closure must not belong to the
    /// main actor (its isolation check would stop the app).
    nonisolated private static func artwork(_ image: UIImage) -> MPMediaItemArtwork {
        MPMediaItemArtwork(boundsSize: image.size) { @Sendable _ in image }
    }

    /// Siri Remote and Control Center. MediaPlayer may call these off the main thread, so they
    /// hop to the main actor rather than assume it.
    private func wireRemote(_ center: MPRemoteCommandCenter) {
        func on(_ command: MPRemoteCommand, _ action: @escaping @MainActor @Sendable (Playback) -> Void) {
            command.addTarget { @Sendable [weak self] _ in
                Task { @MainActor in if let self { action(self) } }
                return .success
            }
        }
        on(center.playCommand) { $0.play() }
        on(center.pauseCommand) { $0.pause() }
        on(center.togglePlayPauseCommand) { $0.toggle() }
        on(center.nextTrackCommand) { $0.next() }
        on(center.previousTrackCommand) { $0.previous() }
        center.changePlaybackPositionCommand.addTarget { @Sendable [weak self] event in
            guard let event = event as? MPChangePlaybackPositionCommandEvent else { return .commandFailed }
            let seconds = event.positionTime
            Task { @MainActor in self?.seek(to: seconds) }
            return .success
        }
    }
}

extension Array {
    subscript(safe index: Int) -> Element? { indices.contains(index) ? self[index] : nil }
}
