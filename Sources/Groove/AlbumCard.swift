import SwiftUI

/// The page grid: five tiles across (four beside the Library list), the same in shelves and grids
/// so rows line up.
enum Layout {
    static let spacing: CGFloat = 48
    static func grid(_ columns: Int = 5) -> [GridItem] {
        Array(repeating: GridItem(.flexible(), spacing: spacing, alignment: .top), count: columns)
    }
}

/// An album tile: the cover takes tvOS's focus lift and shine; title and artist sit below.
struct AlbumCard: View {
    let album: Album

    var body: some View {
        NavigationLink(value: Route.album(album.id)) {
            Tile(coverId: album.coverArt, title: album.name, subtitle: album.displayArtist ?? album.artist)
        }
        .buttonStyle(.borderless)
        .contextMenu { AlbumMenu(album: album) }
    }
}

struct ArtistCard: View {
    @Environment(MyLibrary.self) private var library
    let artist: Artist

    var body: some View {
        NavigationLink(value: Route.artist(artist.id)) {
            Tile(coverId: artist.coverArt, title: artist.name,
                 subtitle: artist.albumCount == 1 ? "1 album" : "\(artist.albumCount) albums", round: true)
        }
        .buttonStyle(.borderless)
        .contextMenu {
            let inLibrary = library.includes(artist.id)
            Button(inLibrary ? "Remove from Library" : "Add to Library", systemImage: inLibrary ? "minus" : "plus") {
                library.toggle(artist.id)
            }
            PinButton(pin: Pin(artist))
        }
    }
}

/// Artwork with a caption, as a button label.
struct Tile<Art: View>: View {
    let title: String
    var subtitle: String?
    var round = false
    @ViewBuilder var art: Art
    @Environment(\.isFocused) private var focused

    /// Square art takes tvOS's own lift, shine and tilt. That effect is square, so round artist
    /// pictures lift by themselves instead.
    @ViewBuilder private var cover: some View {
        if round {
            art.scaleEffect(focused ? 1.1 : 1)
                .shadow(color: .black.opacity(focused ? 0.5 : 0), radius: 24, y: 16)
        } else {
            art.hoverEffect(.highlight)
        }
    }

    var body: some View {
        VStack(alignment: round ? .center : .leading, spacing: 6) {
            cover.padding(.bottom, 22)
            // The lifted art grows over the caption; tvOS moves it down only for its own images.
            Group {
                Text(title).font(.callout).lineLimit(1)
                if let subtitle { Text(subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(1) }
            }
            .offset(y: focused ? 16 : 0)
        }
        .animation(.easeOut(duration: 0.18), value: focused)
    }
}

extension Tile where Art == CoverImage {
    init(coverId: String?, title: String, subtitle: String? = nil, round: Bool = false) {
        self.init(title: title, subtitle: subtitle, round: round) { CoverImage(coverId: coverId, round: round) }
    }
}

/// A titled row of tiles that scrolls sideways, sized to the page grid.
struct Shelf<Content: View>: View {
    let title: String
    var columns = 5
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 30) {  // room for a focused tile to grow up
            Text(title).font(.title3.bold())
            ScrollView(.horizontal) {
                LazyHStack(alignment: .top, spacing: Layout.spacing) {
                    content.containerRelativeFrame(.horizontal, count: columns, spacing: Layout.spacing)
                }
                .scrollTargetLayout()
            }
            .scrollTargetBehavior(.viewAligned)
            .scrollClipDisabled()
            .focusSection()
        }
    }
}

/// Where a tile leads.
enum Route: Hashable {
    case album(String)
    case artist(String)
    case playlist(String)
    case mix(Mix)
}
