import SwiftUI

/// An album tile: cover that lifts on focus, title and artist below.
struct AlbumCard: View {
    let album: Album
    var size: CGFloat = 300

    var body: some View {
        NavigationLink(value: Route.album(album.id)) {
            CoverImage(coverId: album.coverArt, size: size)
        }
        .buttonStyle(.borderless)
        .contextMenu { AlbumMenu(album: album) }
        .overlayCaption(album.name, album.displayArtist ?? album.artist, width: size)
    }
}

/// Where a tile leads.
enum Route: Hashable {
    case album(String)
    case artist(String)
    case playlist(String)
}

extension View {
    /// Title and subtitle under a tile, the way Apple Music lays them out.
    func overlayCaption(_ title: String, _ subtitle: String?, width: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            self
            Text(title).font(.callout).lineLimit(1)
            if let subtitle { Text(subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(1) }
        }
        .frame(width: width, alignment: .leading)
    }
}
