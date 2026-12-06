import AVFoundation
import os

/// A track ready to play: a local file and the queue entry it belongs to.
struct TrackFile: Sendable, Equatable {
    let entry: UUID
    let url: URL
    /// The file's download, while the track plays from a file that is still arriving; nil for a
    /// whole file.
    var growing: Growing?

    static func == (a: TrackFile, b: TrackFile) -> Bool { a.entry == b.entry && a.url == b.url }
}

/// What follows the track playing, as far as the queue knows.
enum NextTrack: Sendable, Equatable {
    /// Nothing: playback ends after this track.
    case none
    /// There is one, but its file is still downloading.
    case pending
    case ready(TrackFile)
    /// Blend into this track over `seconds`: the current one fades out as it fades in.
    case crossfade(TrackFile, seconds: Double)
}

/// Where playback is: the queue entry whose sound is coming out now, and how far into it.
struct EnginePosition: Sendable, Equatable {
    let entry: UUID
    let seconds: Double
}

/// Groove's player. Each track is decoded in half-second chunks on a background queue, converted
/// to the hardware sample rate with Apple's best converter only when the rates differ, and
/// scheduled back to back on an AVAudioPlayerNode, so consecutive tracks join sample-exactly.
///
/// The graph is two players ("decks") → main mixer → output. A deck plays at the hardware rate with
/// its track's own channel layout (5.1 stays 5.1); the mixer maps channels by their labels to what
/// the output offers. A "run" is a stretch of consecutive tracks that share sample rate and channel
/// layout: they share one converter and play gaplessly on one deck. A crossfade starts the next
/// track on the other deck, timed to the exact frame where the fade-out begins. A track with
/// another format and no crossfade starts a new run: a moment of silence at that join only.
final class AudioEngine: @unchecked Sendable {
    /// Called on the main queue when the last track ends or a track cannot be played.
    var onEnded: (@MainActor @Sendable () -> Void)?
    /// The entry, what to tell the listener, and whether the file is at fault (rather than the sound output).
    var onFailure: (@MainActor @Sendable (UUID, String, Bool) -> Void)?

    private let queue = DispatchQueue(label: "groove.audio", qos: .userInteractive)
    private let engine = AVAudioEngine()
    private let decks = [Deck(), Deck()]
    private let log = Logger(subsystem: "com.bbergle.groove", category: "audio")

    // Everything below belongs to `queue`, except what `shared` guards.
    /// The deck playing the current track; the other one is idle or finishing a fade-out.
    private var active = 0
    private var paused = false
    private var configurationObserver: NSObjectProtocol?
    /// Files whose frames the decoder has already indexed, so a jump into them is instant. A FLAC
    /// opened afresh is indexed only as far as it is read: jumping to 9:00 in a long hi-res file
    /// read its way there (2 s on a Mac, about 10 on the Apple TV), and every jump opened the file anew.
    private var indexed: [URL: AVAudioFile] = [:]
    /// Oldest first; the current and next tracks are always the newest.
    private var indexedOrder: [URL] = []
    private var indexing: Set<URL> = []

    /// What the main thread reads: each deck's timeline of tracks on its own clock.
    private let shared = OSAllocatedUnfairLock(initialState: Shared())

    private struct Shared {
        /// Timelines of the decks, oldest first; the newest one being heard wins.
        var views: [DeckView] = []
        var outputRate: Double = 48_000
        var ended = false
        var lastPosition: EnginePosition?
        var details = AudioDetails()
        /// Channels of the mixer → output connection: what actually reaches tvOS.
        var mixChannels = 0
        /// A deck has run dry waiting for the rest of its file to download.
        var holding = false
    }

    private struct DeckView: @unchecked Sendable {
        let player: AVAudioPlayerNode
        var timeline: [Mark]
    }

    /// Where a track starts on a deck's sample clock, and what point of the track that is.
    private struct Mark {
        let track: TrackFile
        let playerFrame: AVAudioFramePosition
        let trackSeconds: Double
    }

    /// One player with its run. Lives on `queue`.
    private final class Deck: @unchecked Sendable {
        let player = AVAudioPlayerNode()
        var format: AVAudioFormat?
        var run: Run?
        var generation = 0
        var outstanding = 0
        /// Fading out under the next track: when its run ends it just goes quiet.
        var fading = false
        /// The next track has been started on the other deck for this deck's fade-out.
        var handedOver = false
        /// Paused with nothing left to play, waiting for more of a file that is still downloading:
        /// its clock stands still meanwhile, so positions stay true.
        var held = false
    }

    private var deck: Deck { decks[active] }
    private var otherDeck: Deck { decks[1 - active] }

    init() {
        for deck in decks { engine.attach(deck.player) }
        configurationObserver = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange, object: engine, queue: nil) { [weak self] _ in
            guard let self else { return }
            queue.async { self.recoverFromConfigurationChange() }
        }
    }

    // MARK: Control (any thread)

    /// Plays `track` from `seconds`, with `next` queued behind it.
    func start(_ track: TrackFile, at seconds: Double = 0, next: NextTrack, play: Bool = true) {
        queue.async { self.begin(track, at: seconds, next: next, play: play) }
    }

    /// Changes what follows `entry`. Ignored when the engine has already moved past `entry`
    /// (it decodes a couple of seconds ahead); `position()` then shows the new entry and the
    /// caller sends the next one again.
    func setNext(_ next: NextTrack, after entry: UUID) {
        queue.async {
            let deck = self.deck
            guard let run = deck.run, !run.finishing, !deck.handedOver, run.sources.first?.track.entry == entry else { return }
            if run.starved, case .ready(let track) = next {
                // The sound ran dry waiting for this file, and the player's clock ran on through the
                // silence: start the track afresh so positions stay true.
                self.begin(track, at: 0, next: .pending, play: !self.paused)
                return
            }
            run.next = next
            switch next {
            case .ready(let track), .crossfade(let track, _): self.index(track.url)  // jumps in it are instant once it plays
            default: break
            }
            if case .crossfade(_, let seconds) = next { run.armFadeOut(seconds: seconds) }
            if run.waiting { self.fill(deck) }
        }
    }

    func pause() {
        queue.async {
            self.paused = true
            for deck in self.decks { deck.player.pause() }
            // Stop the output too: tvOS judges "playing" by whether sound is going out, and with
            // the engine running (silently) it answers the remote's play/pause button with Pause.
            self.engine.pause()
        }
    }

    // ponytail: pausing in the second or so before a scheduled crossfade starts and resuming
    // starts the incoming track at once rather than on its frame; harmless, rare.
    func resume() {
        queue.async {
            guard self.deck.run != nil else { return }
            self.paused = false
            if !self.engine.isRunning { try? self.engine.start() }
            for deck in self.decks where deck.run != nil && !deck.held { deck.player.play() }
        }
    }

    func stop() {
        queue.async { self.reset() }
    }

    // MARK: Reading (any thread)

    var isPlaying: Bool { engine.isRunning && decks.contains { $0.player.isPlaying } }
    var hasEnded: Bool { shared.withLock { $0.ended } }
    /// Silent for now: the song plays faster than its file arrives, or a jump went past what is here.
    var isHolding: Bool { shared.withLock { $0.holding } }
    /// A track is loaded (playing or paused), so resuming makes sense.
    var hasTrack: Bool { shared.withLock { !$0.views.isEmpty } }
    var details: AudioDetails {
        shared.withLock { state in
            var details = state.details
            details.mixChannels = state.mixChannels
            return details
        }
    }

    /// The entry being heard now and how far into it, allowing for the output's latency. During a
    /// crossfade that is the incoming track as soon as its first frame is heard.
    func position() -> EnginePosition? {
        let (views, rate, last) = shared.withLock { ($0.views, $0.outputRate, $0.lastPosition) }
        for view in views.reversed() where !view.timeline.isEmpty {
            guard let nodeTime = view.player.lastRenderTime, nodeTime.isSampleTimeValid,
                  let playerTime = view.player.playerTime(forNodeTime: nodeTime) else { continue }
            let latency = AVAudioFramePosition(view.player.outputPresentationLatency * rate)
            let heard = playerTime.sampleTime - latency
            guard heard >= 0 || view.timeline[0].playerFrame > 0 || views.count == 1 else { continue }
            let mark = view.timeline.last { $0.playerFrame <= max(0, heard) } ?? view.timeline[0]
            let seconds = mark.trackSeconds + Double(max(0, heard - mark.playerFrame)) / rate
            let position = EnginePosition(entry: mark.track.entry, seconds: seconds)
            shared.withLock { if !$0.views.isEmpty { $0.lastPosition = position } }  // not after a stop in between
            return position
        }
        if let first = views.last?.timeline.first, last == nil {
            return EnginePosition(entry: first.track.entry, seconds: first.trackSeconds)
        }
        return last
    }

    // MARK: Runs (queue)

    private func begin(_ track: TrackFile, at seconds: Double, next: NextTrack, play: Bool) {
        reset()
        guard let (run, startSeconds) = open(track, at: seconds, outputRate: nil, fadeIn: 0) else { return }
        if let growing = track.growing {
            // Once it is whole: a copy indexed from half a file would end where the download stood.
            growing.whenEnded { [weak self] in
                guard let self, growing.failure == nil else { return }
                queue.async { self.index(track.url) }
            }
        } else {
            index(track.url)
        }
        let deck = self.deck
        connect(deck, run.output, restartingEngine: true)
        deck.run = run
        if case .crossfade(_, let seconds) = next { run.armFadeOut(seconds: seconds) }
        shared.withLock {
            $0.ended = false
            $0.views = [DeckView(player: deck.player, timeline: [Mark(track: track, playerFrame: 0, trackSeconds: startSeconds)])]
            $0.lastPosition = EnginePosition(entry: track.entry, seconds: startSeconds)
        }
        paused = !play
        do {
            if !engine.isRunning { try engine.start() }
        } catch {
            return fail(track.entry, "The sound output wouldn't start: \(error.localizedDescription)", file: false)
        }
        fill(deck)
        if deck.outstanding == 0, run.stalled {
            hold(deck, true)  // a jump past what has downloaded: nothing to play yet
        } else if play {
            deck.player.play()
        }
        if !play { engine.pause() }  // no silent output while paused; see pause()
    }

    /// Opens a track as a new run. `outputRate` nil asks tvOS for the track's own rate first
    /// (only when nothing else is playing); during a crossfade the current rate is kept.
    private func open(_ track: TrackFile, at seconds: Double, outputRate: Double?, fadeIn: Double) -> (Run, Double)? {
        let file: AVAudioFile
        // Read before the file is opened: the decoder sees at least this much of a download.
        let seen = track.growing?.bytes ?? 0, partial = !(track.growing?.ended ?? true)
        do {
            file = try reusable(track.url) ?? AVAudioFile(forReading: track.url)
        } catch {
            fail(track.entry, "Couldn't open the file: \(error.localizedDescription)")
            return nil
        }
        let format = TrackFormat(file.processingFormat)
        let rate: Double
        if let outputRate {
            rate = outputRate
        } else {
            let hardwareRate = AudioSession.prepare(sampleRate: format.sampleRate, channels: format.channels)
            rate = hardwareRate > 0 ? hardwareRate : format.sampleRate
        }
        guard let output = format.playerFormat(at: rate) else {
            fail(track.entry, "Groove can't play audio with \(format.channels) channels.", file: false)
            return nil
        }
        let startFrame = min(AVAudioFramePosition(max(0, seconds) * format.sampleRate), max(0, file.length - 1))
        file.framePosition = startFrame
        let run = Run(format: format, output: output, next: .pending)
        run.fadeInFrames = AVAudioFramePosition(fadeIn * format.sampleRate)
        run.reopen = { [weak self] url in self?.reusable(url) ?? (try? AVAudioFile(forReading: url)) }
        let startSeconds = Double(startFrame) / format.sampleRate
        run.sources.append(Source(track: track, file: file, startSeconds: startSeconds, partial: partial, seenBytes: seen))
        shared.withLock {
            $0.outputRate = rate
            $0.details = AudioDetails(source: format, sourceFile: file.fileFormat, output: output, converting: run.converter != nil)
        }
        log.info("Playing \(track.url.lastPathComponent, privacy: .public): \(format.description, privacy: .public) -> \(output.sampleRate) Hz, converter \(run.converter != nil), fade-in \(fadeIn) s")
        return (run, startSeconds)
    }

    /// An indexed copy of this file that no deck is reading, to jump in without the decoder reading
    /// its way to the spot.
    private func reusable(_ url: URL) -> AVAudioFile? {
        guard let file = indexed[url] else { return nil }
        let busy = decks.contains { $0.run?.sources.contains { $0.file === file } ?? false }
        return busy ? nil : file
    }

    /// Opens the file once more in the background and reads its last frame, which makes the decoder
    /// index every frame; that copy then serves jumps. Keeps the few most recent.
    private func index(_ url: URL) {
        guard indexed[url] == nil, !indexing.contains(url) else { return }
        indexing.insert(url)
        DispatchQueue.global(qos: .utility).async {
            let file = try? AVAudioFile(forReading: url)
            if let file, let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 1) {
                file.framePosition = max(0, file.length - 1)
                try? file.read(into: buffer)
            }
            self.queue.async {
                self.indexing.remove(url)
                guard let file else { return }
                self.indexed[url] = file
                self.indexedOrder.append(url)
                while self.indexedOrder.count > 4 { self.indexed[self.indexedOrder.removeFirst()] = nil }
            }
        }
    }

    /// Stops both decks and forgets their runs; the engine itself keeps running so the output
    /// (HDMI) stays locked.
    private func reset() {
        for deck in decks { clear(deck) }
        shared.withLock {
            $0.views = []
            $0.ended = false
            // Nothing is loaded: without this the queue would follow the engine back to the song
            // it last played (after a stop for a song that wouldn't download).
            $0.lastPosition = nil
        }
    }

    private func clear(_ deck: Deck) {
        deck.generation += 1
        deck.outstanding = 0
        deck.run = nil
        deck.fading = false
        deck.handedOver = false
        hold(deck, false)
        deck.player.stop()
        deck.player.volume = 1
    }

    /// Connects a deck at `format`. Only a deck change while nothing else plays may restart the
    /// engine; during a crossfade the incoming deck is connected live.
    private func connect(_ deck: Deck, _ format: AVAudioFormat, restartingEngine: Bool) {
        guard deck.format != format else { return }
        let restart = restartingEngine && engine.isRunning
        if restart { engine.stop() }
        if restartingEngine { connectOutput() }
        engine.disconnectNodeOutput(deck.player)
        engine.connect(deck.player, to: engine.mainMixerNode, format: format)
        deck.format = format
        if restart { engine.prepare() }
    }

    /// Connects the mixer to the output at the hardware's current channel count and speaker map.
    /// AVAudioEngine keeps a connection's old format when the hardware changes (stereo at launch,
    /// 6 channels once a 5.1 track asks for them), which would fold surround down to stereo.
    private func connectOutput() {
        // The session, not outputNode, has the current hardware: outputNode reports the old
        // format until the engine restarts.
        let session = AVAudioSession.sharedInstance()
        let rate = session.sampleRate, channels = AVAudioChannelCount(session.outputNumberOfChannels)
        guard rate > 0, channels > 0 else { return }
        let format = channels > 2
            ? AVAudioFormat(standardFormatWithSampleRate: rate, channelLayout: AudioSession.outputLayout(channels: channels))
            : AVAudioFormat(standardFormatWithSampleRate: rate, channels: channels)
        guard let format else { return }
        engine.connect(engine.mainMixerNode, to: engine.outputNode, format: format)
        shared.withLock { $0.mixChannels = Int(format.channelCount) }
        log.info("Output: \(format.description, privacy: .public)")
    }

    /// Keeps about two seconds scheduled ahead of what a deck is playing.
    private func fill(_ deck: Deck) {
        guard let run = deck.run, !run.stalled else { return }  // stalled: `awaitDownload` carries on
        let generation = deck.generation
        while deck.outstanding < 4 {
            let chunk = run.read(log: log)
            if chunk.switched, let source = run.sources.first {
                // A run starts at frame 0 of its deck's clock, so its frames are the deck's.
                let mark = Mark(track: source.track, playerFrame: chunk.switchFrame, trackSeconds: source.startSeconds)
                let player = deck.player
                shared.withLock { state in
                    guard let at = state.views.lastIndex(where: { $0.player === player }) else { return }
                    state.views[at].timeline.append(mark)
                    if state.views[at].timeline.count > 8 { state.views[at].timeline.removeFirst() }
                }
            }
            if let buffer = chunk.buffer, buffer.frameLength > 0 {
                deck.outstanding += 1
                deck.player.scheduleBuffer(buffer, completionCallbackType: .dataConsumed) { [weak self] _ in
                    guard let self else { return }
                    self.queue.async {
                        guard deck.generation == generation else { return }
                        deck.outstanding -= 1
                        if deck.outstanding == 0, deck.run?.waiting == true {
                            deck.run?.starved = true
                            self.log.info("Ran dry waiting for the next track")
                        }
                        if deck.outstanding == 0, deck.run?.stalled == true {
                            deck.player.pause()
                            self.hold(deck, true)
                            self.log.info("Ran dry waiting for the rest of the file")
                        }
                        self.fill(deck)
                    }
                }
            }
            if let frame = run.fadeStartOutputFrame, !deck.handedOver, case .crossfade(let next, let seconds) = run.next {
                deck.handedOver = true
                startCrossfade(from: deck, at: frame, into: next, seconds: seconds)
            }
            if chunk.failed {
                if let source = run.sources.first { fail(source.track.entry, source.track.growing?.failure ?? "The file couldn't be read.") }
                return
            }
            if run.stalled { return awaitDownload(deck, run) }
            if run.waiting { return }
            if run.finished {
                scheduleEnd(of: deck)
                return
            }
            if (chunk.buffer?.frameLength ?? 0) == 0 { return }  // nothing came; wait for the next callback
        }
    }

    private func hold(_ deck: Deck, _ held: Bool) {
        deck.held = held
        shared.withLock { $0.holding = decks.contains(where: \.held) }
    }

    /// The file playing is still downloading and has been read as far as it had come: carries on
    /// once a good piece more is here (so it isn't opened again for every packet). If the sound
    /// has run dry by then (the music plays faster than it arrives, or a jump went past what is
    /// here), it waits for all of the file instead: one wait, as before, rather than a stutter.
    private func awaitDownload(_ deck: Deck, _ run: Run) {
        guard let source = run.sources.first, let growing = source.track.growing else { return }
        let generation = deck.generation
        @Sendable func carryOn() {
            queue.async {
                guard deck.generation == generation, deck.run === run else { return }
                if deck.held, !growing.ended { return growing.whenEnded(carryOn) }
                run.stalled = false
                self.fill(deck)
                if deck.held, deck.outstanding > 0 {
                    self.hold(deck, false)
                    if !self.paused { deck.player.play() }
                }
            }
        }
        growing.whenPast(max(source.seenBytes, growing.bytes) + (1 << 20), carryOn)
    }

    /// Starts `next` on the other deck so its first frame plays together with frame `frame` of
    /// `outgoing`, where that deck's fade-out begins.
    private func startCrossfade(from outgoing: Deck, at frame: AVAudioFramePosition, into next: TrackFile, seconds: Double) {
        let incoming = decks[decks[0] === outgoing ? 1 : 0]
        clear(incoming)
        let rate = shared.withLock { $0.outputRate }
        guard let (run, startSeconds) = open(next, at: 0, outputRate: rate, fadeIn: seconds) else { return }
        connect(incoming, run.output, restartingEngine: false)
        incoming.run = run
        outgoing.fading = true
        active = decks[0] === incoming ? 0 : 1
        shared.withLock {
            $0.views.removeAll { $0.player === incoming.player }
            $0.views.append(DeckView(player: incoming.player, timeline: [Mark(track: next, playerFrame: 0, trackSeconds: startSeconds)]))
            if $0.views.count > 2 { $0.views.removeFirst($0.views.count - 2) }
        }
        fill(incoming)
        guard !paused else { return }
        if let nodeTime = outgoing.player.lastRenderTime,
           let startTime = outgoing.player.nodeTime(forPlayerTime: AVAudioTime(sampleTime: frame, atRate: rate)),
           startTime.sampleTime > nodeTime.sampleTime {
            incoming.player.play(at: AVAudioTime(sampleTime: startTime.sampleTime, atRate: startTime.sampleRate))
        } else {
            incoming.player.play()
        }
        log.info("Crossfade into \(next.url.lastPathComponent, privacy: .public) over \(seconds) s at frame \(frame)")
    }

    /// After a deck's last scheduled sound has been heard: the queue ends, a track with another
    /// format starts a new run, or a faded-out deck just goes quiet.
    private func scheduleEnd(of deck: Deck) {
        guard let run = deck.run, !run.finishing else { return }
        run.finishing = true
        let generation = deck.generation
        let marker = AVAudioPCMBuffer(pcmFormat: run.output, frameCapacity: 1)!
        marker.frameLength = 1
        deck.player.scheduleBuffer(marker, completionCallbackType: .dataPlayedBack) { [weak self] _ in
            guard let self else { return }
            self.queue.async {
                guard deck.generation == generation else { return }
                if deck.fading {
                    let player = deck.player
                    self.clear(deck)
                    self.shared.withLock { $0.views.removeAll { $0.player === player } }
                } else if case .ready(let next) = run.next, run.nextIncompatible {
                    self.begin(next, at: 0, next: .pending, play: !self.paused)
                } else {
                    self.finish()
                }
            }
        }
    }

    private func finish() {
        shared.withLock { $0.ended = true }
        let ended = onEnded
        DispatchQueue.main.async { MainActor.assumeIsolated { ended?() } }
    }

    private func fail(_ entry: UUID, _ message: String, file: Bool = true) {
        log.error("\(message, privacy: .public)")
        let failure = onFailure
        DispatchQueue.main.async { MainActor.assumeIsolated { failure?(entry, message, file) } }
    }

    /// The hardware changed (another receiver, sample rate, channel count): the engine stopped
    /// itself. Start again from where the listener was.
    private func recoverFromConfigurationChange() {
        guard let run = deck.run, let source = run.sources.first else { return }
        let position = shared.withLock { $0.lastPosition }
        let resumeAt = position?.entry == source.track.entry ? position?.seconds ?? 0 : source.startSeconds
        log.info("Audio configuration changed; restarting at \(resumeAt) s")
        for deck in decks { deck.format = nil }
        begin(source.track, at: resumeAt, next: run.next, play: !paused)
    }
}

// MARK: - Formats

/// A track's decoded format: rate, channels and the channel layout as Groove plays it.
struct TrackFormat: Equatable, CustomStringConvertible {
    let sampleRate: Double
    let channels: AVAudioChannelCount
    /// The layout tag the player is told; nil for mono and stereo.
    let layoutTag: AudioChannelLayoutTag?

    init(_ format: AVAudioFormat) {
        sampleRate = format.sampleRate
        channels = format.channelCount
        layoutTag = channels > 2 ? Self.playable(format.channelLayout?.layoutTag, channels: channels) : nil
    }

    /// FLAC's 5.1 with a channel mask is labeled with rear surrounds (WAVE_5_1_B), which the mixer
    /// drops on a 5.1 receiver: relabel it as standard surrounds. Unlabeled files get the usual
    /// order for their channel count.
    static func playable(_ tag: AudioChannelLayoutTag?, channels: AVAudioChannelCount) -> AudioChannelLayoutTag {
        switch tag {
        case kAudioChannelLayoutTag_WAVE_5_1_B: return kAudioChannelLayoutTag_MPEG_5_1_A
        case let tag? where tag != kAudioChannelLayoutTag_UseChannelDescriptions
            && tag != kAudioChannelLayoutTag_UseChannelBitmap && AudioChannelLayoutTag_GetNumberOfChannels(tag) == channels:
            return tag
        default:
            switch channels {
            case 3: return kAudioChannelLayoutTag_MPEG_3_0_A
            case 4: return kAudioChannelLayoutTag_Quadraphonic
            case 5: return kAudioChannelLayoutTag_MPEG_5_0_A
            case 6: return kAudioChannelLayoutTag_MPEG_5_1_A
            case 7: return kAudioChannelLayoutTag_MPEG_6_1_A
            case 8: return kAudioChannelLayoutTag_MPEG_7_1_C
            default: return kAudioChannelLayoutTag_DiscreteInOrder | channels
            }
        }
    }

    /// Float32, non-interleaved, at `rate`, with this track's layout.
    func playerFormat(at rate: Double) -> AVAudioFormat? {
        if let layoutTag, let layout = AVAudioChannelLayout(layoutTag: layoutTag) {
            return AVAudioFormat(standardFormatWithSampleRate: rate, channelLayout: layout)
        }
        return AVAudioFormat(standardFormatWithSampleRate: rate, channels: channels)
    }

    /// The decoded file format relabeled with the playable layout, for reading into.
    var relabeled: AVAudioFormat? { playerFormat(at: sampleRate) }

    var description: String {
        let layout = layoutTag.map { "layout 0x\(String($0, radix: 16))" } ?? (channels == 1 ? "mono" : "stereo")
        return "\(Int(sampleRate)) Hz, \(channels) ch, \(layout)"
    }
}

/// What the Audio details panel shows about the sound path.
struct AudioDetails: Sendable, Equatable {
    var sourceRate: Double = 0
    var sourceChannels: Int = 0
    var sourceLayout: String = ""
    var sourceCodec: String = ""
    var playerRate: Double = 0
    var playerChannels: Int = 0
    /// What Groove's mixer sends to tvOS.
    var mixChannels: Int = 0
    var converting = false

    init() {}

    init(source: TrackFormat, sourceFile: AVAudioFormat, output: AVAudioFormat, converting: Bool) {
        sourceRate = source.sampleRate
        sourceChannels = Int(source.channels)
        sourceLayout = source.layoutTag.map(layoutName) ?? (source.channels == 1 ? "Mono" : "Stereo")
        sourceCodec = codecName(sourceFile.streamDescription.pointee.mFormatID)
        playerRate = output.sampleRate
        playerChannels = Int(output.channelCount)
        self.converting = converting
    }
}

func layoutName(_ tag: AudioChannelLayoutTag) -> String {
    switch tag {
    case kAudioChannelLayoutTag_MPEG_5_1_A: "5.1 (L R C LFE Ls Rs)"
    case kAudioChannelLayoutTag_MPEG_5_0_A: "5.0"
    case kAudioChannelLayoutTag_MPEG_7_1_C: "7.1"
    case kAudioChannelLayoutTag_MPEG_6_1_A: "6.1"
    case kAudioChannelLayoutTag_Quadraphonic: "Quad"
    default: "\(AudioChannelLayoutTag_GetNumberOfChannels(tag)) channels"
    }
}

func codecName(_ id: AudioFormatID) -> String {
    switch id {
    case kAudioFormatFLAC: "FLAC"
    case kAudioFormatAppleLossless: "ALAC"
    case kAudioFormatMPEG4AAC, kAudioFormatMPEG4AAC_HE, kAudioFormatMPEG4AAC_HE_V2: "AAC"
    case kAudioFormatMPEGLayer3: "MP3"
    case kAudioFormatLinearPCM: "PCM"
    case kAudioFormatOpus: "Opus"
    case kAudioFormatAC3: "Dolby Digital"
    case kAudioFormatEnhancedAC3: "Dolby Digital Plus"
    default: "Other"
    }
}

// MARK: - Decoding

/// One track being read.
// Run and Source live on the engine's serial queue only; @unchecked Sendable lets its callbacks carry them.
final class Source: @unchecked Sendable {
    let track: TrackFile
    var file: AVAudioFile
    let startSeconds: Double
    /// Opened while the file was still downloading. The decoder only ever sees what was there
    /// then, so reading stops short of the end and the file is opened again (`Run.refresh`).
    var partial: Bool
    /// How much of the download was here when `file` was opened.
    var seenBytes: Int64

    init(track: TrackFile, file: AVAudioFile, startSeconds: Double, partial: Bool = false, seenBytes: Int64 = 0) {
        self.track = track
        self.file = file
        self.startSeconds = startSeconds
        self.partial = partial
        self.seenBytes = seenBytes
    }
}

/// Consecutive tracks of one format, read and (when rates differ) converted as one stream so the
/// joins stay sample-exact.
final class Run: @unchecked Sendable {
    let format: TrackFormat
    let output: AVAudioFormat
    let converter: AVAudioConverter?
    /// Frames to read from the file per chunk: half a second.
    let chunkFrames: AVAudioFrameCount
    var sources: [Source] = []
    var next: NextTrack
    /// Output frames read so far in this run.
    private var produced: AVAudioFramePosition = 0
    var waiting = false
    var finished = false
    var finishing = false
    var nextIncompatible = false
    /// Everything scheduled has played while waiting for the next track's file.
    var starved = false
    /// The track being read is still downloading and has been read as far as it has come.
    var stalled = false
    /// Opens a file afresh; the engine's hands back a copy it has indexed when it has one.
    var reopen: (URL) -> AVAudioFile? = { try? AVAudioFile(forReading: $0) }
    /// Input frames read so far in this run (equal to output frames when not converting).
    private var inputRead: AVAudioFramePosition = 0
    /// Fade-in over the first frames of the run's first track, in file frames.
    var fadeInFrames: AVAudioFramePosition = 0
    /// Fade-out over the end of the current track: where it starts and how long, in file frames.
    private var fadeOutStart: AVAudioFramePosition?
    private var fadeOutFrames: AVAudioFramePosition = 0
    /// The output frame (on this run's clock) where the fade-out begins, once read that far.
    private(set) var fadeStartOutputFrame: AVAudioFramePosition?

    /// Fades the current track out over its last `seconds` (or what is left of it).
    func armFadeOut(seconds: Double) {
        guard let source = sources.first, fadeOutStart == nil else { return }
        let frames = AVAudioFramePosition(seconds * format.sampleRate)
        fadeOutStart = max(source.file.framePosition, source.file.length - frames)
        fadeOutFrames = max(1, source.file.length - fadeOutStart!)
    }
    /// Input frames handed to the converter, and where the newest track began among them.
    private var inputFed: AVAudioFramePosition = 0

    init(format: TrackFormat, output: AVAudioFormat, next: NextTrack) {
        self.format = format
        self.output = output
        self.next = next
        chunkFrames = AVAudioFrameCount(format.sampleRate / 2)
        if format.sampleRate != output.sampleRate, let input = format.relabeled,
           let converter = AVAudioConverter(from: input, to: output) {
            converter.sampleRateConverterAlgorithm = AVSampleRateConverterAlgorithm_Mastering
            converter.sampleRateConverterQuality = AVAudioQuality.max.rawValue
            self.converter = converter
        } else {
            converter = nil
        }
    }

    struct Chunk {
        var buffer: AVAudioPCMBuffer?
        /// The next track begins in this chunk, at output frame `switchFrame` counted from the
        /// start of the run.
        var switched = false
        var switchFrame: AVAudioFramePosition = 0
        var failed = false
    }

    /// Set by `readInput` when it moves on to the next track or cannot read.
    private var switched = false
    private var failed = false

    /// The next chunk at the player's format. Nil buffer with `waiting` while the next track's
    /// file is still downloading, or with `finished` at the end.
    func read(log: Logger) -> Chunk {
        var chunk = Chunk()
        guard !finished else { return chunk }
        switched = false
        failed = false
        if let converter {
            let capacity = AVAudioFrameCount(Double(chunkFrames) * output.sampleRate / format.sampleRate) + 1024
            guard let out = AVAudioPCMBuffer(pcmFormat: output, frameCapacity: capacity) else { return chunk }
            let ratio = output.sampleRate / format.sampleRate
            var switchInput: AVAudioFramePosition?
            var error: NSError?
            let status = converter.convert(to: out, error: &error) { [self] frames, inputStatus in
                let wasSwitched = switched
                guard let piece = readInput(frames, log: log) else {
                    inputStatus.pointee = finished ? .endOfStream : .noDataNow
                    return nil
                }
                if switched && !wasSwitched { switchInput = inputFed }
                inputFed += AVAudioFramePosition(piece.frameLength)
                inputStatus.pointee = .haveData
                return piece
            }
            if status == .error {
                log.error("Converter failed: \(error?.localizedDescription ?? "?", privacy: .public)")
                failed = true
            }
            chunk.buffer = out
            if let switchInput {
                // Input frames before the new track, at the output rate: the converter keeps
                // lengths exact, so this is where the new track's first sample comes out.
                chunk.switched = true
                chunk.switchFrame = AVAudioFramePosition((Double(switchInput) * ratio).rounded())
            }
        } else {
            chunk.buffer = readInput(chunkFrames, log: log)
            chunk.switched = switched  // a switch always lands on a chunk's first frame here
            chunk.switchFrame = produced
        }
        produced += AVAudioFramePosition(chunk.buffer?.frameLength ?? 0)
        chunk.failed = failed
        return chunk
    }

    /// Up to `frames` frames from the current track, moving on to the next one when it ends.
    private func readInput(_ frames: AVAudioFrameCount, log: Logger) -> AVAudioPCMBuffer? {
        while let source = sources.first {
            let left = AVAudioFrameCount(max(0, source.file.length - source.file.framePosition))
            if left > 0 {
                guard let raw = AVAudioPCMBuffer(pcmFormat: source.file.processingFormat, frameCapacity: min(frames, left)) else {
                    failed = true
                    return nil
                }
                let first = source.file.framePosition
                var problem: Error?
                do { try source.file.read(into: raw, frameCount: min(frames, left)) } catch { problem = error }
                if source.partial, problem != nil || raw.frameLength == 0, let growing = source.track.growing {
                    // The end of what had downloaded when the file was opened, not of the song.
                    if refresh(source, from: growing, at: first, log: log) { continue }
                    if !growing.ended {
                        stalled = true
                        return nil
                    }
                }
                if let problem {
                    log.error("Read failed: \(problem.localizedDescription, privacy: .public)")
                    failed = true
                    return nil
                }
                applyFades(raw, from: first)
                inputRead += AVAudioFramePosition(raw.frameLength)
                return relabel(raw)
            }
            // This track is done: carry straight on into the next one if it matches.
            switch next {
            case .none:
                finished = true
                return nil
            case .pending:
                waiting = true
                return nil
            case .crossfade:
                // The next track plays on the other deck; this one just ends (it has faded out).
                finished = true
                return nil
            case .ready(let track):
                guard let file = try? AVAudioFile(forReading: track.url) else {
                    log.error("Couldn't open the next track; ending after this one.")
                    finished = true
                    return nil
                }
                if TrackFormat(file.processingFormat) != format {
                    nextIncompatible = true
                    finished = true
                    return nil
                }
                waiting = false
                sources = [Source(track: track, file: file, startSeconds: 0)]
                next = .pending
                switched = true
            }
        }
        finished = true
        return nil
    }

    /// Opens a downloading file again at `frame` when more of it has come since it was last opened
    /// (measured: the samples are the same as from the whole file). False when nothing new is here.
    private func refresh(_ source: Source, from growing: Growing, at frame: AVAudioFramePosition, log: Logger) -> Bool {
        let ended = growing.ended, bytes = growing.bytes  // before opening: the decoder sees at least this
        guard growing.failure == nil, ended || bytes > source.seenBytes, let file = reopen(source.track.url) else { return false }
        file.framePosition = frame
        (source.file, source.seenBytes, source.partial) = (file, bytes, !ended)
        log.info("Opened \(source.track.url.lastPathComponent, privacy: .public) again at frame \(frame): \(bytes) bytes\(ended ? ", all of it" : "")")
        return true
    }

    /// Equal-power fades, applied to the decoded samples so they land on exact frames:
    /// sine up over the first `fadeInFrames` of the run, cosine down from `fadeOutStart`.
    private func applyFades(_ buffer: AVAudioPCMBuffer, from first: AVAudioFramePosition) {
        let count = Int(buffer.frameLength)
        guard count > 0, let channels = buffer.floatChannelData else { return }
        let fadeIn = inputRead < fadeInFrames
        var fadeOut = false
        if let start = fadeOutStart, first + AVAudioFramePosition(count) > start {
            fadeOut = true
            if fadeStartOutputFrame == nil {
                let inputAtStart = inputRead + max(0, start - first)
                fadeStartOutputFrame = AVAudioFramePosition((Double(inputAtStart) * output.sampleRate / format.sampleRate).rounded())
            }
        }
        guard fadeIn || fadeOut else { return }
        for i in 0..<count {
            var gain: Float = 1
            let runFrame = inputRead + AVAudioFramePosition(i)
            if runFrame < fadeInFrames {
                gain *= Float(sin(Double.pi / 2 * Double(runFrame) / Double(fadeInFrames)))
            }
            if let start = fadeOutStart {
                let into = first + AVAudioFramePosition(i) - start
                if into >= 0 { gain *= Float(cos(Double.pi / 2 * min(1, Double(into) / Double(fadeOutFrames)))) }
            }
            if gain != 1 {
                for c in 0..<Int(buffer.format.channelCount) { channels[c][i] *= gain }
            }
        }
    }

    /// The same samples, labeled with the layout the player plays (no copy).
    private func relabel(_ buffer: AVAudioPCMBuffer) -> AVAudioPCMBuffer? {
        guard format.layoutTag != nil, let target = converter == nil ? output : format.relabeled,
              buffer.format != target else { return buffer }
        let owner = Keep(buffer)
        let view = AVAudioPCMBuffer(pcmFormat: target, bufferListNoCopy: buffer.audioBufferList) { _ in
            withExtendedLifetime(owner) {}
        }
        view?.frameLength = buffer.frameLength
        return view
    }
}

/// Keeps a decoded buffer alive while a relabeled view of its samples is in use.
private final class Keep: @unchecked Sendable {
    let buffer: AVAudioPCMBuffer
    init(_ buffer: AVAudioPCMBuffer) { self.buffer = buffer }
}
