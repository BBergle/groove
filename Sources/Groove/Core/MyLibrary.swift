import Foundation
import Observation

/// Your library: everything on the server, minus the artists you hid with Remove from Library.
/// Liking an album keeps it in your library even when its artist is hidden, and Liked Songs keeps
/// every song you like. The same rule holds on every kind of server; none of them knows which
/// artists are whose. Search always covers the whole server.
/// Kept per server (ids are the server's), on the device and in iCloud so other Apple devices share it.
@MainActor @Observable
final class MyLibrary {
    private(set) var hiddenArtistIds: Set<String> = []
    /// Which server's library: set on sign-in.
    var server: String? { didSet { load() } }

    private let cloud = NSUbiquitousKeyValueStore.default
    private var key: String? { server.map { "hiddenArtists " + $0 } }

    init() {
        NotificationCenter.default.addObserver(forName: NSUbiquitousKeyValueStore.didChangeExternallyNotification,
                                               object: cloud, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.load() }
        }
        cloud.synchronize()
    }

    /// Whether things by this artist belong in your library.
    func includes(_ artistId: String?) -> Bool { Self.includes(artistId, hidden: hiddenArtistIds) }
    func includes(_ album: Album) -> Bool { Self.includes(album, hidden: hiddenArtistIds) }

    nonisolated static func includes(_ artistId: String?, hidden: Set<String>) -> Bool {
        artistId.map { !hidden.contains($0) } ?? true
    }
    nonisolated static func includes(_ album: Album, hidden: Set<String>) -> Bool {
        album.starred != nil || includes(album.artistId, hidden: hidden)
    }

    func toggle(_ artistId: String) {
        if hiddenArtistIds.contains(artistId) { hiddenArtistIds.remove(artistId) } else { hiddenArtistIds.insert(artistId) }
        save()
    }

    private func load() {
        guard let key else { hiddenArtistIds = []; return }
        let local = UserDefaults.standard.stringArray(forKey: key) ?? []
        let synced = cloud.array(forKey: key) as? [String]
        // iCloud wins once it has the list, so showing an artist again on one device sticks on the others.
        hiddenArtistIds = Set(synced ?? local)
    }

    private func save() {
        guard let key else { return }
        let list = hiddenArtistIds.sorted()
        UserDefaults.standard.set(list, forKey: key)
        cloud.set(list, forKey: key)
    }
}
