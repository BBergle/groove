import SwiftUI

/// Something you pinned to the top of Home. It keeps what its tile shows, so the shelf draws
/// without asking the server.
struct Pin: Codable, Hashable, Identifiable, Sendable {
    enum Kind: String, Codable, Sendable { case song, album, artist, playlist }
    var kind: Kind
    var itemId: String
    var title: String
    var subtitle: String?
    var coverArt: String?
    var id: String { kind.rawValue + ":" + itemId }
}

extension Pin {
    init(_ song: Song) {
        self.init(kind: .song, itemId: song.id, title: song.title,
                  subtitle: "Song · " + (song.displayArtist ?? song.artist ?? ""), coverArt: song.coverArt)
    }
    init(_ album: Album) {
        self.init(kind: .album, itemId: album.id, title: album.name, subtitle: album.displayArtist ?? album.artist, coverArt: album.coverArt)
    }
    init(_ artist: Artist) { self.init(kind: .artist, itemId: artist.id, title: artist.name, subtitle: "Artist", coverArt: artist.coverArt) }
    init(_ playlist: Playlist) {
        self.init(kind: .playlist, itemId: playlist.id, title: playlist.name, subtitle: "Playlist", coverArt: playlist.coverArt)
    }
}

/// Pin or Unpin, for long-press menus.
struct PinButton: View {
    @Environment(MyLibrary.self) private var library
    let pin: Pin

    var body: some View {
        let pinned = library.isPinned(pin)
        Button(pinned ? "Unpin" : "Pin", systemImage: pinned ? "pin.slash" : "pin") { library.togglePin(pin) }
    }
}

/// A pin's tile on Home: a song plays, the rest open their page.
struct PinCard: View {
    @Environment(Account.self) private var account
    @Environment(Playback.self) private var playback
    let pin: Pin

    var body: some View {
        Group {
            switch pin.kind {
            case .song:
                Button {
                    guard let client = account.client else { return }
                    Task { if let song = try? await client.song(pin.itemId) { playback.setQueue([song]) } }
                } label: { tile }
            case .album: NavigationLink(value: Route.album(pin.itemId)) { tile }
            case .artist: NavigationLink(value: Route.artist(pin.itemId)) { tile }
            case .playlist: NavigationLink(value: Route.playlist(pin.itemId)) { tile }
            }
        }
        .buttonStyle(.borderless)
        .contextMenu { PinButton(pin: pin) }
    }

    private var tile: some View {
        Tile(coverId: pin.coverArt, title: pin.title, subtitle: pin.subtitle, round: pin.kind == .artist)
    }
}
