import Foundation
import Observation

/// Your library, Apple Music style: the server is the catalog, and the artists you add are your
/// library. By default Library, New Releases, Recently Added, Deep Cuts and Shuffle Library show
/// only those; Settings can show everything on the server instead. Search always covers the server.
/// Kept per server (ids are the server's), on the device and in iCloud so other Apple devices share it.
@MainActor @Observable
final class MyLibrary {
    /// Settings: everything on the server rather than only the artists you added.
    var showsEverything = UserDefaults.standard.bool(forKey: "libraryShowsEverything") {
        didSet { UserDefaults.standard.set(showsEverything, forKey: "libraryShowsEverything") }
    }
    private(set) var artistIds: Set<String> = []
    /// Which server's library: set on sign-in.
    var server: String? { didSet { load() } }

    private let cloud = NSUbiquitousKeyValueStore.default
    private var key: String? { server.map { "addedArtists " + $0 } }

    init() {
        NotificationCenter.default.addObserver(forName: NSUbiquitousKeyValueStore.didChangeExternallyNotification,
                                               object: cloud, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.load() }
        }
        cloud.synchronize()
    }

    func contains(_ artistId: String?) -> Bool { artistId.map(artistIds.contains) ?? false }
    /// Whether something by this artist belongs on the library's pages.
    func includes(_ artistId: String?) -> Bool { showsEverything || contains(artistId) }
    /// The artists to keep to, or nil for everything.
    var scope: Set<String>? { showsEverything ? nil : artistIds }

    func toggle(_ artistId: String) {
        if artistIds.contains(artistId) { artistIds.remove(artistId) } else { artistIds.insert(artistId) }
        save()
    }

    /// Adds these artists all at once (adding everything on the server today, say, so only
    /// artists that arrive later have to be added one by one).
    func add(_ ids: [String]) {
        artistIds.formUnion(ids)
        save()
    }

    private func load() {
        guard let key else { artistIds = []; return }
        let local = UserDefaults.standard.stringArray(forKey: key) ?? []
        let synced = cloud.array(forKey: key) as? [String] ?? []
        artistIds = Set(local).union(synced)
    }

    private func save() {
        guard let key else { return }
        let list = artistIds.sorted()
        UserDefaults.standard.set(list, forKey: key)
        cloud.set(list, forKey: key)
    }
}
