import SwiftUI

/// What happens to the sound between the file and the receiver: the file's format, what Groove
/// plays, and what tvOS actually sends out. Flags where it converts or folds down channels.
struct AudioDetailsView: View {
    @Environment(Playback.self) private var playback
    @State private var output = AudioSession.snapshot()

    var body: some View {
        let audio = playback.audio
        let song = playback.current
        ScrollView {
            VStack(alignment: .leading, spacing: 36) {
                // What the music is, big, the way Apple Music heads its lossless sheet.
                VStack(spacing: 8) {
                    let badges = song.map { qualityBadges([$0]) } ?? []
                    Label(badges.isEmpty ? codec(audio, song) : badges.joined(separator: " · "), systemImage: "waveform")
                        .font(.title3.bold())
                    Text([song?.bitDepth.map { "\($0)-bit" }, hz(audio.sourceRate)].compactMap { $0 }.joined(separator: " / ")
                         + " " + codec(audio, song))
                        .font(.callout).foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity)

                VStack(alignment: .leading, spacing: 10) {
                    let warnings = warnings(audio)
                    let converted = conversion(audio)
                    if warnings.isEmpty && converted == nil { status("Bit-perfect to your receiver", icon: "checkmark.seal.fill", color: .green) }
                    // A rate change is normal (the output runs at another rate) and done at mastering quality: said plainly.
                    if let converted { status(converted, icon: "arrow.left.arrow.right", color: .secondary) }
                    ForEach(warnings, id: \.self) { status($0, icon: "exclamationmark.triangle.fill", color: .yellow) }
                }

                Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 30, verticalSpacing: 14) {
                    // Where it plays from, and where else the same song is.
                    let servers = song.map { (playback.client as? MergedServer)?.serverNames(of: $0.id) ?? [] } ?? []
                    if let from = servers.first {
                        row("Server", [from], more: [servers.count > 1 ? "also on " + servers.dropFirst().joined(separator: ", ") : nil])
                    }
                    row("File", [codec(audio, song), hz(audio.sourceRate), song?.bitDepth.map { "\($0)-bit" }, audio.sourceLayout])
                    row("Groove", [hz(audio.playerRate), "\(audio.playerChannels) ch",
                                   audio.converting ? "converted, mastering quality" : "no conversion",
                                   audio.mixChannels > 0 && audio.mixChannels != audio.playerChannels ? "mixed to \(audio.mixChannels) ch" : nil])
                    row("Output", [port, hz(output.sampleRate), "\(output.channels) of \(output.maximumChannels) ch"],
                        more: [output.channelLabels.isEmpty ? nil : output.channelLabels.joined(separator: " "),
                               output.renderingMode == "Not applicable" ? nil : output.renderingMode,
                               output.spatialAudio ? "Spatial Audio" : nil,
                               "\(output.latencyMs) ms",
                               abs(output.preferredSampleRate - output.sampleRate) > 1 ? "asked for \(hz(output.preferredSampleRate))" : nil])
                }
                .font(.callout)
            }
            .fixedSize(horizontal: true, vertical: false)  // one column as wide as its longest line, beside the cover
            .frame(maxWidth: .infinity, alignment: .leading)
            .focusable()  // so a long panel (many speakers) can still scroll
        }
        .defaultScrollAnchor(.center)  // level with the cover rather than up at the top
        .task {
            while !Task.isCancelled {
                output = AudioSession.snapshot()
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }

    private func warnings(_ audio: AudioDetails) -> [String] {
        var out: [String] = []
        if audio.mixChannels > 0 && audio.sourceChannels > audio.mixChannels {
            out.append("Groove mixes \(audio.sourceChannels) channels down to \(audio.mixChannels).")
        }
        if audio.sourceChannels > output.channels && output.channels > 0 {
            out.append("Folded down from \(audio.sourceChannels) to \(output.channels) channels.")
        }
        return out
    }

    private func conversion(_ audio: AudioDetails) -> String? {
        guard audio.sourceRate > 0 && output.sampleRate > 0 && abs(audio.sourceRate - output.sampleRate) > 1 else { return nil }
        return "Converted from \(hz(audio.sourceRate)) to \(hz(output.sampleRate))"
    }

    /// The port's name, with its kind when that says something more ("HDMI", not "Speaker (Speaker)").
    private var port: String {
        output.portName == output.portType ? output.portName : "\(output.portName) (\(output.portType))"
    }

    private func status(_ text: String, icon: String, color: Color) -> some View {
        Label { Text(text) } icon: { Image(systemName: icon).foregroundStyle(color) }.font(.callout)
    }

    /// A stop on the way to the receiver: its name, then what it does, a second line if needed.
    private func row(_ title: String, _ parts: [String?], more: [String?] = []) -> some View {
        GridRow {
            Text(title).foregroundStyle(.secondary).font(.caption)
            VStack(alignment: .leading, spacing: 4) {
                Text(parts.compactMap { $0 }.joined(separator: " · "))
                let extra = more.compactMap { $0 }
                if !extra.isEmpty { Text(extra.joined(separator: " · ")).foregroundStyle(.secondary) }
            }
        }
    }

    /// "FLAC", or "ALAC (m4a)" when the container says more than the codec.
    private func codec(_ audio: AudioDetails, _ song: Song?) -> String {
        let suffix = song?.suffix?.lowercased() ?? ""
        guard !audio.sourceCodec.isEmpty else { return suffix.uppercased() }
        return suffix.isEmpty || suffix == audio.sourceCodec.lowercased() ? audio.sourceCodec : "\(audio.sourceCodec) (\(suffix))"
    }

    private func hz(_ rate: Double) -> String {
        guard rate > 0 else { return "—" }
        let khz = rate / 1000
        return khz == khz.rounded() ? "\(Int(khz)) kHz" : String(format: "%.1f kHz", khz)
    }
}
