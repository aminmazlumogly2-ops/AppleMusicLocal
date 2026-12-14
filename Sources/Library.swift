import Foundation
import Combine

/// Локальная медиатека. Вся БД — один JSON в Library/Application Support
/// (НЕ Caches/tmp, НЕ App Group): переживает переподпись/обновление поверх
/// через iloader/SideStore при том же bundle id и не зависит от UserDefaults.
final class LibraryStore: ObservableObject {
    @Published var tracks: [Track] = []
    @Published var playlists: [Playlist] = []
    @Published var history: [String] = []
    @Published var favorites: Set<String> = []
    @Published var banned: Set<String> = []
    @Published var pinnedPlaylists: [UUID] = []
    @Published var pinnedTracks: [String] = []
    @Published var playCounts: [String: Int] = [:]
    @Published var playSeconds: [String: Double] = [:]
    @Published var hiddenFromLibrary: Set<String> = []   // удалено из медиатеки, но осталось в плейлистах
    @Published var searchHistory: [String] = []
    @Published var lyricsCache: [String: String] = [:]   // trackID -> plain lyrics (офлайн вместе с треком)
    @Published var syncedLyricsCache: [String: [LyricLine]] = [:]

    var instances: [String] {
        get { (UserDefaults.standard.stringArray(forKey: "musicapp.instances") ?? []).filter { !$0.isEmpty } }
        set { UserDefaults.standard.set(newValue, forKey: "musicapp.instances") }
    }
    var pipedInstances: [String] {
        get { (UserDefaults.standard.stringArray(forKey: "musicapp.piped") ?? []).filter { !$0.isEmpty } }
        set { UserDefaults.standard.set(newValue, forKey: "musicapp.piped") }
    }

    private var storeURL: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Muzyka", isDirectory: true)
        try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        return base.appendingPathComponent("library.json")
    }

    init() { load() }

    func track(_ id: String) -> Track? { tracks.first { $0.id == id } }
    var libraryTracks: [Track] { tracks.filter { !hiddenFromLibrary.contains($0.id) } }

    func add(_ tracks: [Track]) {
        for t in tracks where self.tracks.first(where: { $0.id == t.id }) == nil {
            self.tracks.append(t)
        }
        save()
    }
    func upsert(_ track: Track) {
        if let i = tracks.firstIndex(where: { $0.id == track.id }) { tracks[i] = track }
        else { tracks.append(track) }
        save()
    }
    func markPlayed(_ id: String) {
        history.removeAll { $0 == id }
        history.insert(id, at: 0)
        history = Array(history.prefix(300))
        playCounts[id, default: 0] += 1
        save()
    }
    func addPlaySeconds(_ id: String, _ seconds: Double) {
        playSeconds[id, default: 0] += seconds
        save()
    }
    func toggleBan(_ id: String) {
        if banned.contains(id) { banned.remove(id) } else { banned.insert(id) }
        save()
    }
    func togglePin(_ id: UUID) {
        if pinnedPlaylists.contains(id) { pinnedPlaylists.removeAll { $0 == id } }
        else { pinnedPlaylists.append(id) }
        save()
    }
    func togglePinTrack(_ id: String) {
        if pinnedTracks.contains(id) { pinnedTracks.removeAll { $0 == id } }
        else { pinnedTracks.insert(id, at: 0) }
        save()
    }
    func toggleFavorite(_ id: String) {
        if favorites.contains(id) { favorites.remove(id) } else { favorites.insert(id) }
        save()
    }
    func removeFromLibrary(_ id: String) {
        hiddenFromLibrary.insert(id)   // трек остаётся в плейлистах (track(_:) его находит)
        save()
    }
    func restoreToLibrary(_ id: String) {
        hiddenFromLibrary.remove(id)
        save()
    }
    func addSearchHistory(_ q: String) {
        let t = q.trimmingCharacters(in: .whitespaces)
        guard !t.isEmpty else { return }
        searchHistory.removeAll { $0.lowercased() == t.lowercased() }
        searchHistory.insert(t, at: 0)
        searchHistory = Array(searchHistory.prefix(20))
        save()
    }
    func clearSearchHistory() { searchHistory = []; save() }

    var tasteTracks: [Track] {
        var out: [Track] = []
        var seen = Set<String>()
        for id in history where !banned.contains(id) && seen.insert(id).inserted {
            if let t = track(id) { out.append(t) }
        }
        let byPlays = playCounts.sorted { $0.value > $1.value }.map(\.key)
        for id in byPlays where !banned.contains(id) && seen.insert(id).inserted {
            if let t = track(id) { out.append(t) }
        }
        for id in favorites where seen.insert(id).inserted {
            if let t = track(id) { out.append(t) }
        }
        return out
    }
    func createPlaylist(name: String, folder: String? = nil) -> Playlist {
        let p = Playlist(name: name, folder: folder)
        playlists.append(p); save(); return p
    }
    func createFolder(name: String) -> Playlist {
        let p = Playlist(name: name, isFolder: true)
        playlists.append(p); save(); return p
    }
    func deletePlaylist(_ id: UUID) {
        playlists.removeAll { $0.id == id }
        pinnedPlaylists.removeAll { $0 == id }
        save()
    }
    func renamePlaylist(_ id: UUID, to name: String) {
        guard let i = playlists.firstIndex(where: { $0.id == id }), !name.isEmpty else { return }
        playlists[i].name = name; save()
    }
    func addToPlaylist(_ playlistID: UUID, trackID: String) {
        guard let i = playlists.firstIndex(where: { $0.id == playlistID }),
              !playlists[i].trackIDs.contains(trackID) else { return }
        playlists[i].trackIDs.append(trackID); save()
    }
    func removeFromPlaylist(_ playlistID: UUID, trackID: String) {
        guard let i = playlists.firstIndex(where: { $0.id == playlistID }) else { return }
        playlists[i].trackIDs.removeAll { $0 == trackID }; save()
    }
    func moveInPlaylist(_ playlistID: UUID, from: IndexSet, to: Int) {
        guard let i = playlists.firstIndex(where: { $0.id == playlistID }) else { return }
        playlists[i].trackIDs.move(fromOffsets: from, toOffset: to); save()
    }
    var recentTracks: [Track] { history.compactMap { track($0) } }
    var realPlaylists: [Playlist] { playlists.filter { !$0.isFolder } }
    var folders: [Playlist] { playlists.filter { $0.isFolder } }
    func playlists(inFolder folderName: String?) -> [Playlist] {
        realPlaylists.filter { $0.folder == folderName }
    }

    // Replay
    var totalMinutes: Double { playSeconds.values.reduce(0, +) / 60.0 }
    var topTracks: [Track] {
        playCounts.sorted { $0.value > $1.value }.prefix(10).compactMap { track($0.key) }
    }
    var topArtists: [(name: String, count: Int)] {
        var counts: [String: Int] = [:]
        for (id, c) in playCounts { if let t = track(id) { counts[t.artist, default: 0] += c } }
        return counts.sorted { $0.value > $1.value }.prefix(10).map { ($0.key, $0.value) }
    }
    var topGenres: [(name: String, count: Int)] {
        var counts: [String: Int] = [:]
        for (id, c) in playCounts { if let t = track(id), let g = t.genre { counts[g, default: 0] += c } }
        return counts.sorted { $0.value > $1.value }.prefix(10).map { ($0.key, $0.value) }
    }

    // MARK: - Persistence (Application Support JSON; офлайн-аудио — в Documents/OfflineMusic)

    struct Snapshot: Codable {
        var tracks: [Track]; var playlists: [Playlist]; var history: [String]
        var favorites: [String]; var banned: [String] = []
        var pinnedPlaylists: [UUID] = []; var pinnedTracks: [String] = []
        var playCounts: [String: Int] = [:]; var playSeconds: [String: Double] = [:]
        var hiddenFromLibrary: [String] = []; var searchHistory: [String] = []
        var lyricsCache: [String: String] = [:]
        var syncedLyricsCache: [String: [LyricLine]] = [:]
    }

    func snapshot() -> Snapshot {
        Snapshot(tracks: tracks, playlists: playlists, history: history,
                 favorites: Array(favorites), banned: Array(banned),
                 pinnedPlaylists: pinnedPlaylists, pinnedTracks: pinnedTracks,
                 playCounts: playCounts, playSeconds: playSeconds,
                 hiddenFromLibrary: Array(hiddenFromLibrary), searchHistory: searchHistory,
                 lyricsCache: lyricsCache, syncedLyricsCache: syncedLyricsCache)
    }
    func restore(_ s: Snapshot) {
        tracks = s.tracks; playlists = s.playlists; history = s.history
        favorites = Set(s.favorites); banned = Set(s.banned)
        pinnedPlaylists = s.pinnedPlaylists; pinnedTracks = s.pinnedTracks
        playCounts = s.playCounts; playSeconds = s.playSeconds
        hiddenFromLibrary = Set(s.hiddenFromLibrary); searchHistory = s.searchHistory
        lyricsCache = s.lyricsCache; syncedLyricsCache = s.syncedLyricsCache
        save()
    }
    func save() {
        let s = snapshot()
        if let data = try? JSONEncoder().encode(s) {
            try? data.write(to: storeURL, options: [.atomic])
        }
    }
    private func load() {
        if let data = try? Data(contentsOf: storeURL),
           let s = try? JSONDecoder().decode(Snapshot.self, from: data) {
            restoreWithoutSave(s); return
        }
        // Миграция со старой схемы (UserDefaults) — если вдруг осталась.
        if let data = UserDefaults.standard.data(forKey: "musika.library.v1"),
           let s = try? JSONDecoder().decode(Snapshot.self, from: data) {
            restoreWithoutSave(s); save()
        }
    }
    private func restoreWithoutSave(_ s: Snapshot) {
        tracks = s.tracks; playlists = s.playlists; history = s.history
        favorites = Set(s.favorites); banned = Set(s.banned)
        pinnedPlaylists = s.pinnedPlaylists; pinnedTracks = s.pinnedTracks
        playCounts = s.playCounts; playSeconds = s.playSeconds
        hiddenFromLibrary = Set(s.hiddenFromLibrary); searchHistory = s.searchHistory
        lyricsCache = s.lyricsCache; syncedLyricsCache = s.syncedLyricsCache
    }
}
