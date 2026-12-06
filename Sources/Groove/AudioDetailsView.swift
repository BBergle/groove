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
            VStack(alignment: .leading, spacing: 14) {
                Text("Audio Details").font(.title3.bold())
                let warnings = warnings(audio)
                if warnings.isEmpty {
                    pill("Bit-perfect", icon: "checkmark.seal.fill", color: .green)
                }
                ForEach(warnings, id: \.self) { pill($0, icon: "exclamationmark.triangle.fill", color: .yellow) }
                card("File", icon: "doc",
                     headline: [codec(audio, song), hz(audio.sourceRate), song?.bitDepth.map { "\($0)-bit" }].compactMap { $0 }.joined(separator: " · "),
                     detail: "\(audio.sourceChannels) ch · \(audio.sourceLayout)")
                arrow
                card("Groove", icon: "waveform",
                     headline: "\(hz(audio.playerRate)) · \(audio.playerChannels) ch",
                     detail: [audio.converting ? "Converted, mastering quality" : "No conversion",
                              audio.mixChannels > 0 && audio.mixChannels != audio.playerChannels ? "mixed to \(audio.mixChannels) ch" : nil].compactMap { $0 }.joined(separator: " · "))
                arrow
                card("Apple TV → " + port, icon: "appletv",
                     headline: "\(hz(output.sampleRate)) · \(output.channels) of \(output.maximumChannels) ch",
                     detail: [output.channelLabels.isEmpty ? nil : output.channelLabels.joined(separator: " "),
                              output.renderingMode == "Not applicable" ? nil : output.renderingMode,
                              output.spatialAudio ? "Spatial Audio" : nil,
                              "\(output.latencyMs) ms",
                              abs(output.preferredSampleRate - output.sampleRate) > 1 ? "asked for \(hz(output.preferredSampleRate))" : nil]
                        .compactMap { $0 }.joined(separator: " · "))
            }
            .focusable()  // so a long panel (many speakers) can still scroll
        }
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
        if audio.sourceRate > 0 && output.sampleRate > 0 && abs(audio.sourceRate - output.sampleRate) > 1 {
            out.append("Converted from \(hz(audio.sourceRate)) to \(hz(output.sampleRate)).")
        }
        return out
    }

    /// The port's name, with its kind when that says something more ("HDMI", not "Speaker (Speaker)").
    private var port: String {
        output.portName == output.portType ? output.portName : "\(output.portName) (\(output.portType))"
    }

    private func pill(_ text: String, icon: String, color: Color) -> some View {
        Label { Text(text) } icon: { Image(systemName: icon).foregroundStyle(color) }
            .font(.caption.bold())
            .padding(.horizontal, 18).padding(.vertical, 8)
            .glassEffect(.regular.tint(.black.opacity(0.3)), in: .capsule)
    }

    /// One stop on the way from the file to the receiver.
    private func card(_ title: String, icon: String, headline: String, detail: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Label(title.uppercased(), systemImage: icon).font(.caption2.bold()).foregroundStyle(.secondary)
            Text(headline).font(.callout.bold())
            Text(detail).font(.caption).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 28).padding(.vertical, 20)
        .glassEffect(.regular.tint(.black.opacity(0.3)), in: .rect(cornerRadius: 24))
    }

    private var arrow: some View {
        Image(systemName: "arrow.down").font(.caption.bold()).foregroundStyle(.secondary).frame(maxWidth: .infinity)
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
