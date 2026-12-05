import AVFoundation
import os

/// A track ready to play: a local file and the queue entry it belongs to.
struct TrackFile: Sendable, Equatable {
    let entry: UUID
    let url: URL
}

/// What follows the track playing, as far as the queue knows.
enum NextTrack: Sendable, Equatable {
    /// Nothing: playback ends after this track.
    case none
    /// There is one, but its file is still downloading.
    case pending
    case ready(TrackFile)
}

/// Where playback is: the queue entry whose sound is coming out now, and how far into it.
struct EnginePosition: Sendable, Equatable {
    let entry: UUID
    let seconds: Double
}

/// Groove's player. Each track is decoded in half-second chunks on a background queue, converted
/// to the hardware sample rate with Apple's best converter only when the rates differ, and
/// scheduled back to back on one AVAudioPlayerNode, so consecutive tracks join sample-exactly.
///
/// The graph is player → main mixer → output. The player runs at the hardware rate with the track's
/// own channel layout (5.1 stays 5.1); the mixer maps channels by their labels to what the output
/// offers. A "run" is a stretch of consecutive tracks that share sample rate and channel layout:
/// they share one converter and play gaplessly. A track with another format starts a new run,
/// which costs a moment of silence at the join.
// ponytail: format changes between tracks leave a short gap; a second player node prepared ahead
// would hide it, and is also what crossfade needs.
final class AudioEngine: @unchecked Sendable {
    /// Called on the main queue when the last track ends or a track cannot be played.
    var onEnded: (@MainActor @Sendable () -> Void)?
    var onFailure: (@MainActor @Sendable (UUID, String) -> Void)?

    private let queue = DispatchQueue(label: "groove.audio", qos: .userInteractive)
    private let engine = AVAudioEngine()
    private let player = AVAudioPlayerNode()
    private let log = Logger(subsystem: "com.bbergle.groove", category: "audio")

    // Everything below belongs to `queue`, except what `shared` guards.
    private var run: Run?
    private var playerFormat: AVAudioFormat?
    private var generation = 0
    private var outstanding = 0
    private var paused = false
    private var configurationObserver: NSObjectProtocol?

    /// What the main thread reads: the timeline of tracks on the player's clock.
    private let shared = OSAllocatedUnfairLock(initialState: Shared())

    private struct Shared {
        var timeline: [Mark] = []
        var outputRate: Double = 48_000
        var ended = false
        var lastPosition: EnginePosition?
        var details = AudioDetails()
    }

    /// Where a track starts on the player's sample clock, and what point of the track that is.
    private struct Mark {
        let track: TrackFile
        let playerFrame: AVAudioFramePosition
        let trackSeconds: Double
    }

    init() {
        engine.attach(player)
        configurationObserver = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange, object: engine, queue: nil) { [weak self] _ in
            self?.queue.async { self?.recoverFromConfigurationChange() }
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
            guard let run = self.run, !run.finishing, run.sources.first?.track.entry == entry else { return }
            if run.starved, case .ready(let track) = next {
                // The sound ran dry waiting for this file, and the player's clock ran on through the
                // silence: start the track afresh so positions stay true.
                self.begin(track, at: 0, next: .pending, play: !self.paused)
                return
            }
            run.next = next
            if run.waiting { self.fill() }
        }
    }

    func pause() {
        queue.async {
            self.paused = true
            self.player.pause()
        }
    }

    func resume() {
        queue.async {
            guard self.run != nil else { return }
            self.paused = false
            if !self.engine.isRunning { try? self.engine.start() }
            self.player.play()
        }
    }

    func stop() {
        queue.async { self.reset() }
    }

    // MARK: Reading (any thread)

    var isPlaying: Bool { player.isPlaying && engine.isRunning }
    var hasEnded: Bool { shared.withLock { $0.ended } }
    /// A track is loaded (playing or paused), so resuming makes sense.
    var hasTrack: Bool { shared.withLock { !$0.timeline.isEmpty } }
    var details: AudioDetails { shared.withLock { $0.details } }

    /// The entry being heard now and how far into it, allowing for the output's latency.
    func position() -> EnginePosition? {
        let (timeline, rate, last) = shared.withLock { ($0.timeline, $0.outputRate, $0.lastPosition) }
        guard !timeline.isEmpty else { return last }
        guard let nodeTime = player.lastRenderTime, nodeTime.isSampleTimeValid,
              let playerTime = player.playerTime(forNodeTime: nodeTime) else {
            return last ?? EnginePosition(entry: timeline[0].track.entry, seconds: timeline[0].trackSeconds)
        }
        let latency = AVAudioFramePosition((player.outputPresentationLatency) * rate)
        let heard = max(0, playerTime.sampleTime - latency)
        let mark = timeline.last { $0.playerFrame <= heard } ?? timeline[0]
        let seconds = mark.trackSeconds + Double(max(0, heard - mark.playerFrame)) / rate
        let position = EnginePosition(entry: mark.track.entry, seconds: seconds)
        shared.withLock { $0.lastPosition = position }
        return position
    }

    // MARK: Runs (queue)

    private func begin(_ track: TrackFile, at seconds: Double, next: NextTrack, play: Bool) {
        reset()
        let file: AVAudioFile
        do {
            file = try AVAudioFile(forReading: track.url)
        } catch {
            return fail(track.entry, "Couldn't open the file: \(error.localizedDescription)")
        }
        let format = TrackFormat(file.processingFormat)
        let hardwareRate = AudioSession.prepare(sampleRate: format.sampleRate, channels: format.channels)
        let outputRate = hardwareRate > 0 ? hardwareRate : format.sampleRate
        guard let output = format.playerFormat(at: outputRate) else {
            return fail(track.entry, "Groove can't play audio with \(format.channels) channels.")
        }
        connectPlayer(output)
        let startFrame = AVAudioFramePosition(max(0, seconds) * format.sampleRate)
        guard startFrame < file.length else { return finish() }
        file.framePosition = startFrame
        let run = Run(format: format, output: output, next: next)
        run.sources.append(Source(track: track, file: file, startSeconds: Double(startFrame) / format.sampleRate))
        self.run = run
        shared.withLock {
            $0.outputRate = outputRate
            $0.ended = false
            $0.timeline = [Mark(track: track, playerFrame: 0, trackSeconds: Double(startFrame) / format.sampleRate)]
            $0.lastPosition = EnginePosition(entry: track.entry, seconds: Double(startFrame) / format.sampleRate)
            $0.details = AudioDetails(source: format, sourceFile: file.fileFormat, output: output, converting: run.converter != nil)
        }
        paused = !play
        do {
            if !engine.isRunning { try engine.start() }
        } catch {
            return fail(track.entry, "The sound output wouldn't start: \(error.localizedDescription)")
        }
        fill()
        if play { player.play() }
        log.info("Playing \(track.url.lastPathComponent, privacy: .public): \(format.description, privacy: .public) -> \(output.sampleRate) Hz, converter \(run.converter != nil)")
    }

    /// Stops everything scheduled and forgets the run; the engine itself keeps running so the
    /// output (HDMI) stays locked.
    private func reset() {
        generation += 1
        outstanding = 0
        run = nil
        player.stop()
        shared.withLock {
            $0.timeline = []
            $0.ended = false
        }
    }

    private func connectPlayer(_ format: AVAudioFormat) {
        guard playerFormat != format else { return }
        let wasRunning = engine.isRunning
        if wasRunning { engine.stop() }
        engine.disconnectNodeOutput(player)
        // The mixer → output connection is left to the engine, so it follows the hardware.
        engine.connect(player, to: engine.mainMixerNode, format: format)
        playerFormat = format
        engine.prepare()
    }

    /// Keeps about two seconds scheduled ahead of what is playing.
    private func fill() {
        guard let run else { return }
        let generation = self.generation
        while outstanding < 4 {
            let chunk = run.read(log: log)
            if chunk.switched, let source = run.sources.first {
                // A run starts at frame 0 of the player's clock, so its frames are the player's.
                let mark = Mark(track: source.track, playerFrame: chunk.switchFrame, trackSeconds: source.startSeconds)
                shared.withLock {
                    $0.timeline.append(mark)
                    if $0.timeline.count > 8 { $0.timeline.removeFirst($0.timeline.count - 8) }
                }
            }
            if let buffer = chunk.buffer, buffer.frameLength > 0 {
                outstanding += 1
                player.scheduleBuffer(buffer, completionCallbackType: .dataConsumed) { [weak self] _ in
                    self?.queue.async {
                        guard let self, self.generation == generation else { return }
                        self.outstanding -= 1
                        if self.outstanding == 0, self.run?.waiting == true {
                            self.run?.starved = true
                            self.log.info("Ran dry waiting for the next track")
                        }
                        self.fill()
                    }
                }
            }
            if chunk.failed {
                if let source = run.sources.first { fail(source.track.entry, "The file couldn't be read.") }
                return
            }
            if run.waiting { return }
            if run.finished {
                scheduleEnd(of: run)
                return
            }
            if (chunk.buffer?.frameLength ?? 0) == 0 { return }  // nothing came; wait for the next callback
        }
    }

    /// After the last scheduled sound has been heard: the queue ends, or a track with another
    /// format starts a new run.
    private func scheduleEnd(of run: Run) {
        guard !run.finishing else { return }
        run.finishing = true
        let generation = self.generation
        let marker = AVAudioPCMBuffer(pcmFormat: run.output, frameCapacity: 1)!
        marker.frameLength = 1
        player.scheduleBuffer(marker, completionCallbackType: .dataPlayedBack) { [weak self] _ in
            self?.queue.async {
                guard let self, self.generation == generation else { return }
                if case .ready(let next) = run.next, run.nextIncompatible {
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

    private func fail(_ entry: UUID, _ message: String) {
        log.error("\(message, privacy: .public)")
        let failure = onFailure
        DispatchQueue.main.async { MainActor.assumeIsolated { failure?(entry, message) } }
    }

    /// The hardware changed (another receiver, sample rate, channel count): the engine stopped
    /// itself. Start again from where the listener was.
    private func recoverFromConfigurationChange() {
        guard let run, let source = run.sources.first else { return }
        let position = shared.withLock { $0.lastPosition }
        let resumeAt = position?.entry == source.track.entry ? position?.seconds ?? 0 : source.startSeconds
        log.info("Audio configuration changed; restarting at \(resumeAt) s")
        playerFormat = nil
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
    let file: AVAudioFile
    let startSeconds: Double

    init(track: TrackFile, file: AVAudioFile, startSeconds: Double) {
        self.track = track
        self.file = file
        self.startSeconds = startSeconds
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
                do {
                    try source.file.read(into: raw, frameCount: min(frames, left))
                } catch {
                    log.error("Read failed: \(error.localizedDescription, privacy: .public)")
                    failed = true
                    return nil
                }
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
