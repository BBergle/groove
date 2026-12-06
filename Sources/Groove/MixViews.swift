import SwiftUI

/// A mix's artwork: its own colors with the title, as Apple Music draws its mixes.
struct MixArt: View {
    let mix: Mix

    var colors: [Color] {
        switch mix.kind {
        case .weekly: [.pink, .orange]
        case .rediscover: [.teal, .blue]
        case .liked: [.red, .purple]
        case .deepCuts: [.indigo, .mint]
        }
    }

    var body: some View {
        LinearGradient(colors: colors, startPoint: .topLeading, endPoint: .bottomTrailing)
            .aspectRatio(1, contentMode: .fit)
            .overlay(alignment: .bottomLeading) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Groove").font(.caption.bold()).opacity(0.8)
                    Text(mix.title).font(.title3.bold()).lineLimit(2)
                }
                .foregroundStyle(.white)
                .padding(24)
            }
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
    }
}

struct MixCard: View {
    let mix: Mix

    var body: some View {
        NavigationLink(value: Route.mix(mix)) {
            Tile(title: mix.title, subtitle: "Updated Mondays") { MixArt(mix: mix) }
        }
        .buttonStyle(.borderless)
    }
}

/// A mix's page: art, what it is and Play/Shuffle on top, the songs below (like an album).
struct MixView: View {
    @Environment(Playback.self) private var playback
    let mix: Mix
    @FocusState private var playFocused: Bool

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 50) {
                HStack(alignment: .bottom, spacing: 50) {
                    MixArt(mix: mix).frame(width: 360)
                    VStack(alignment: .leading, spacing: 16) {
                        Text(mix.title).font(.title2.bold())
                        Text(mix.blurb).foregroundStyle(.secondary)
                        Text("\(mix.songs.count) songs · \(clock(mix.songs.reduce(0) { $0 + $1.duration })) · Updated Mondays")
                            .font(.caption).foregroundStyle(.secondary)
                        HStack(spacing: 24) {
                            Button { playback.setQueue(mix.songs) } label: { Label("Play", systemImage: "play.fill") }
                                .mainButton(MixArt(mix: mix).colors[0])
                                .focused($playFocused)
                            Button { playback.setQueue(mix.songs.shuffled()) } label: { Label("Shuffle", systemImage: "shuffle") }
                        }
                        .buttonStyle(.glass)
                    }
                }
                .focusSection()
                TrackList(songs: mix.songs)
            }
        }
        .scrollClipDisabled()
        .defaultFocus($playFocused, true)
    }
}
