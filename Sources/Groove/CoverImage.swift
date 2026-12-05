import SwiftUI

/// Server cover art, square (or round for artists). With no `size` it fills the width it is given.
struct CoverImage: View {
    @Environment(Account.self) private var account
    let coverId: String?
    var size: CGFloat? = nil
    var round = false
    @State private var loaded: UIImage?

    /// A few fixed sizes, so the same cover is fetched and cached once for every place it shows.
    private var pixels: Int {
        switch size ?? 320 {
        case ..<100: 200
        case ..<360: 720
        default: 1000
        }
    }

    var body: some View {
        let image = loaded ?? coverId.flatMap { CoverCache.shared.cached($0, pixels: pixels) }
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
            .task(id: coverId.map { "\($0)-\(pixels)" }) {
                guard let coverId, let client = account.client else { loaded = nil; return }
                loaded = await CoverCache.shared.image(coverId, pixels: pixels, client: client)
            }
    }
}
