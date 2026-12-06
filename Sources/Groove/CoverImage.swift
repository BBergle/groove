import SwiftUI

/// Server cover art, square (or round for artists). With no `size` it fills the width it is given.
struct CoverImage: View {
    @Environment(Account.self) private var account
    let coverId: String?
    var size: CGFloat? = nil
    var round = false
    /// Keep showing the last cover until the new one arrives (Now Playing); lists must not, as a
    /// reused row would show another song's art.
    var holdsPrevious = false
    /// The image and the cover it is for: a reused row must not show the cover it had before.
    @State private var loaded: (key: String, image: UIImage)?
    /// Now Playing: the cover on screen, and the one before it, which stays underneath while the
    /// new one fades in (two half-faded covers would let the gray show through: a dim flash).
    @State private var onScreen: UIImage?
    @State private var underneath: UIImage?

    /// A few fixed sizes, so the same cover is fetched and cached once for every place it shows.
    private var pixels: Int {
        switch size ?? 320 {
        case ..<100: 200
        case ..<360: 720
        default: 1000
        }
    }

    private var key: String { coverId.map { "\($0)-\(pixels)" } ?? "" }

    var body: some View {
        let cached = coverId.flatMap { CoverCache.shared.cached($0, pixels: pixels) }
        let held = loaded?.key == key || holdsPrevious ? loaded : nil
        let image = cached ?? held?.image
        // Which cover is on screen: when it changes, Now Playing cross-fades rather than cutting.
        let shown = cached != nil ? key : held?.key
        Rectangle()
            .fill(.quaternary)
            .overlay {
                ZStack {
                    if holdsPrevious, let underneath { Image(uiImage: underneath).resizable().scaledToFill() }
                    if let image {
                        Image(uiImage: image).resizable().scaledToFill()
                            .id(shown)
                            .transition(.opacity)
                    } else {
                        Image(systemName: round ? "music.mic" : "music.note").font(.title).foregroundStyle(.secondary)
                    }
                }
            }
            .animation(holdsPrevious ? .easeInOut(duration: 0.45) : nil, value: shown)
            .onChange(of: shown, initial: true) {
                guard holdsPrevious else { return }
                underneath = onScreen
                onScreen = image
            }
            .aspectRatio(1, contentMode: .fit)
            .frame(width: size, height: size)
            .clipShape(round ? AnyShape(Circle()) : AnyShape(RoundedRectangle(cornerRadius: 12, style: .continuous)))
            .task(id: key) {
                guard let coverId, let client = account.client else { loaded = nil; return }
                if let image = await CoverCache.shared.image(coverId, pixels: pixels, client: client) { loaded = (key, image) }
            }
    }
}
