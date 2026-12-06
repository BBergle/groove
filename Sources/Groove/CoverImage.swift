import SwiftUI

/// Server cover art, square (or round for artists). With no `size` it fills the width it is given.
struct CoverImage: View {
    @Environment(Account.self) private var account
    let coverId: String?
    var size: CGFloat? = nil
    var round = false
    /// The image and the cover it is for: a reused row must not show the cover it had before.
    @State private var loaded: (key: String, image: UIImage)?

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
        let image = coverId.flatMap { CoverCache.shared.cached($0, pixels: pixels) } ?? (loaded?.key == key ? loaded?.image : nil)
        Rectangle()
            .fill(.quaternary)
            .overlay {
                if let image {
                    Image(uiImage: image).resizable().scaledToFill()
                } else {
                    Image(systemName: round ? "music.mic" : "music.note").font(.title).foregroundStyle(.secondary)
                }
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
