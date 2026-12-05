import AVFoundation

/// Groove's audio session, set up the way Apple's tvOS headers describe for a music player that
/// can send multichannel audio over HDMI.
enum AudioSession {
    /// Once at launch: long-form music playback that can supply multichannel content.
    static func configure() {
        let session = AVAudioSession.sharedInstance()
        do {
            try session.setCategory(.playback, mode: .default, policy: .longFormAudio, options: [])
            try session.setSupportsMultichannelContent(true)
            try session.setPrefersInterruptionOnRouteDisconnect(true)
        } catch {
            print("Groove: audio session setup failed: \(error)")
        }
    }

    /// Before a track starts: ask for its rate and channel count, then return the rate the
    /// hardware actually runs at. Both requests are hints; tvOS may keep 48 kHz or 2 channels.
    /// The channel request has to come after activation, because the maximum depends on the
    /// route (the receiver).
    static func prepare(sampleRate: Double, channels: AVAudioChannelCount) -> Double {
        let session = AVAudioSession.sharedInstance()
        var sampleRate = sampleRate
        #if DEBUG
        // GROOVE_TEST_RATE asks for another hardware rate, to try the conversion path in the simulator.
        if let forced = Double(ProcessInfo.processInfo.environment["GROOVE_TEST_RATE"] ?? "") { sampleRate = forced }
        #endif
        try? session.setPreferredSampleRate(sampleRate)
        try? session.setActive(true)
        let wanted = min(Int(channels), max(2, session.maximumOutputNumberOfChannels))
        if session.preferredOutputNumberOfChannels != wanted {
            try? session.setPreferredOutputNumberOfChannels(wanted)
        }
        return session.sampleRate
    }

    /// What the system is doing with Groove's sound right now, for the Audio details panel.
    static func snapshot() -> OutputDetails {
        let session = AVAudioSession.sharedInstance()
        let port = session.currentRoute.outputs.first
        return OutputDetails(
            sampleRate: session.sampleRate,
            preferredSampleRate: session.preferredSampleRate,
            channels: session.outputNumberOfChannels,
            maximumChannels: session.maximumOutputNumberOfChannels,
            portName: port?.portName ?? "None",
            portType: port?.portType.rawValue ?? "",
            channelLabels: port?.channels?.map { label($0.channelLabel) } ?? [],
            spatialAudio: port?.isSpatialAudioEnabled ?? false,
            renderingMode: renderingName(session.renderingMode),
            latencyMs: Int((session.outputLatency * 1000).rounded()))
    }

    private static func renderingName(_ mode: AVAudioSession.RenderingMode) -> String {
        switch mode {
        case .notApplicable: "Not applicable"
        case .monoStereo: "Stereo"
        case .surround: "Surround"
        case .spatialAudio: "Spatial Audio"
        case .dolbyAudio: "Dolby Audio"
        case .dolbyAtmos: "Dolby Atmos"
        @unknown default: "Other"
        }
    }

    private static func label(_ label: AudioChannelLabel) -> String {
        switch label {
        case kAudioChannelLabel_Left: "L"
        case kAudioChannelLabel_Right: "R"
        case kAudioChannelLabel_Center: "C"
        case kAudioChannelLabel_LFEScreen: "LFE"
        case kAudioChannelLabel_LeftSurround: "Ls"
        case kAudioChannelLabel_RightSurround: "Rs"
        case kAudioChannelLabel_RearSurroundLeft: "Rls"
        case kAudioChannelLabel_RearSurroundRight: "Rrs"
        case kAudioChannelLabel_LeftSurroundDirect: "Lsd"
        case kAudioChannelLabel_RightSurroundDirect: "Rsd"
        default: "\(label)"
        }
    }
}

struct OutputDetails: Sendable, Equatable {
    var sampleRate: Double
    var preferredSampleRate: Double
    var channels: Int
    var maximumChannels: Int
    var portName: String
    var portType: String
    var channelLabels: [String]
    var spatialAudio: Bool
    var renderingMode: String
    var latencyMs: Int
}
