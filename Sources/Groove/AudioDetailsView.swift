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
            VStack(alignment: .leading, spacing: 28) {
                Text("Audio Details").font(.title3.bold())
                section("File", [
                    ("Codec", [audio.sourceCodec, song?.suffix?.uppercased()].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")),
                    ("Sample rate", hz(audio.sourceRate)),
                    ("Bit depth", song?.bitDepth.map { "\($0)-bit" } ?? "Unknown"),
                    ("Channels", "\(audio.sourceChannels) · \(audio.sourceLayout)"),
                ])
                section("Groove plays", [
                    ("Sample rate", hz(audio.playerRate) + (audio.converting ? "  (converted, mastering quality)" : "")),
                    ("Channels", "\(audio.playerChannels)"),
                ])
                section("Apple TV sends", [
                    ("Output", "\(output.portName) (\(output.portType))"),
                    ("Sample rate", hz(output.sampleRate) + "  (asked for \(hz(output.preferredSampleRate)))"),
                    ("Channels", "\(output.channels) of \(output.maximumChannels) available"),
                    ("Speaker map", output.channelLabels.isEmpty ? "—" : output.channelLabels.joined(separator: " ")),
                    ("Rendering", output.renderingMode + (output.spatialAudio ? " · Spatial Audio on" : "")),
                    ("Latency", "\(output.latencyMs) ms"),
                ])
                ForEach(warnings(audio), id: \.self) { warning in
                    Label(warning, systemImage: "exclamationmark.triangle").foregroundStyle(.yellow)
                }
            }
            .focusable()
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
        if audio.sourceChannels > output.channels && output.channels > 0 {
            out.append("Folded down from \(audio.sourceChannels) to \(output.channels) channels.")
        }
        if audio.sourceRate > 0 && output.sampleRate > 0 && abs(audio.sourceRate - output.sampleRate) > 1 {
            out.append("Converted from \(hz(audio.sourceRate)) to \(hz(output.sampleRate)).")
        }
        return out
    }

    private func section(_ title: String, _ rows: [(String, String)]) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.headline).foregroundStyle(.secondary)
            ForEach(rows, id: \.0) { row in
                HStack(alignment: .firstTextBaseline) {
                    Text(row.0).frame(width: 260, alignment: .leading).foregroundStyle(.secondary)
                    Text(row.1)
                }
                .font(.callout)
            }
        }
    }

    private func hz(_ rate: Double) -> String {
        guard rate > 0 else { return "—" }
        let khz = rate / 1000
        return khz == khz.rounded() ? "\(Int(khz)) kHz" : String(format: "%.1f kHz", khz)
    }
}
