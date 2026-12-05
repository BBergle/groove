import SwiftUI

/// Server cover art at `size` points, with a quiet placeholder.
// ponytail: no cache yet; signed URLs change salt per request so URLCache can't key them (M4).
struct CoverImage: View {
    @Environment(Account.self) private var account
    let coverId: String?
    var size: CGFloat

    var body: some View {
        AsyncImage(url: url) { image in
            image.resizable().scaledToFill()
        } placeholder: {
            ZStack {
                Rectangle().fill(.quaternary)
                Image(systemName: "music.note").font(.system(size: size / 4)).foregroundStyle(.secondary)
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: 12))
    }

    private var url: URL? {
        guard let coverId, let client = account.client else { return nil }
        return client.coverURL(coverId, size: Int(size * 2))
    }
}
