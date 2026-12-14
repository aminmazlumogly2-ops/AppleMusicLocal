import SwiftUI
import UIKit
import UniformTypeIdentifiers
import AVFoundation

@main
struct MusicApp: App {
    @StateObject private var audio = AudioEngine.shared
    @StateObject private var library = LibraryStore()
    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(audio)
                .environmentObject(library)
                .tint(Color(red: 0.98, green: 0.14, blue: 0.23))
        }
    }
}

struct RootView: View {
    @EnvironmentObject var audio: AudioEngine
    @EnvironmentObject var library: LibraryStore
    @State private var showPlayer = false
    @State private var showCar = false
    @State private var showParty = false

    var body: some View {
        ZStack(alignment: .bottom) {
            TabView {
                HomeView().tabItem { Label("Главная", systemImage: "house.fill") }
                LibraryView().tabItem { Label("Медиатека", systemImage: "music.note.list") }
                SearchView().tabItem { Label("Поиск", systemImage: "magnifyingglass") }
                SettingsView().tabItem { Label("Настройки", systemImage: "gearshape.fill") }
            }
            MiniPlayerView(audio: audio) { showPlayer = true }
                .padding(.bottom, 52)
        }
        .sheet(isPresented: $showPlayer) { FullPlayerView(audio: audio) }
        .fullScreenCover(isPresented: $showCar) { CarModeView(audio: audio) }
        .sheet(isPresented: $showParty) { PartyView(audio: audio) }
        .onChange(of: audio.current?.id) { _, newID in
            if let id = newID { library.markPlayed(id) }
        }
        .onOpenURL { url in handleDeepLink(url) }
        .task {
            audio.volume = Float(UserDefaults.standard.double(forKey: "deviceVolume") == 0 ? 0.7 : UserDefaults.standard.double(forKey: "deviceVolume"))
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                if audio.isPlaying, let id = audio.current?.id {
                    library.addPlaySeconds(id, 1)
                    NotificationCenter.default.post(name: .musicPlayedTick, object: id)
                }
            }
        }
    }

    private func handleDeepLink(_ url: URL) {
        guard url.scheme == "musicapp" else { return }
        let host = url.host()?.lowercased() ?? ""
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        func param(_ n: String) -> String? { items.first(where: { $0.name == n })?.value }
        switch host {
        case "play":
            if let q = param("q"), !q.isEmpty {
                Task {
                    let found = (try? await Catalog.searchSongs(query: q, limit: 20)) ?? []
                    await MainActor.run {
                        guard !found.isEmpty else { return }
                        library.add(found); library.addSearchHistory(q)
                        audio.playQueue(found, startAt: 0, sourceName: q)
                        showPlayer = true
                    }
                }
            } else if let first = library.tasteTracks.first {
                audio.playQueue(library.tasteTracks, startAt: 0, sourceName: "Моя волна")
                showPlayer = true
                _ = first
            }
        case "automode", "car":
            showCar = true
        case "party":
            showParty = true
        case "import":
            if let raw = param("url"), let link = URL(string: raw) {
                Task { await importPlaylist(from: link, name: param("name") ?? "Импортированный плейлист") }
            }
        case "wave":
            Task {
                let tracks = await RecommendationEngine.myWave(library: library)
                await MainActor.run {
                    guard !tracks.isEmpty else { return }
                    library.add(tracks)
                    audio.playQueue(tracks, startAt: 0, sourceName: "Моя волна")
                    showPlayer = true
                }
            }
        default:
            break
        }
    }
    private func importPlaylist(from url: URL, name: String) async {
        if let id = applePlaylistID(from: url) {
            let tracks = (try? await Catalog.lookupAlbum(collectionID: id)) ?? []
            await MainActor.run {
                library.add(tracks)
                let p = library.createPlaylist(name: name)
                for t in tracks { library.addToPlaylist(p.id, trackID: t.id) }
            }
        }
    }
    private func applePlaylistID(from url: URL) -> Int? {
        for p in url.pathComponents.reversed() { if let n = Int(p) { return n } }
        return nil
    }
}

extension Notification.Name { static let musicPlayedTick = Notification.Name("musicapp.playedTick") }

// MARK: - Медиатека

struct LibraryView: View {
    @EnvironmentObject var audio: AudioEngine
    @EnvironmentObject var library: LibraryStore
    @State private var newPlaylistName = ""
    @State private var newFolderName = ""
    @State private var showNew = false
    @State private var showNewFolder = false
    @State private var importText = ""
    @State private var showImport = false
    @State private var showImporter = false
    @State private var showBackupImporter = false
    @State private var showBackupExporter = false
    @State private var backupURL: URL?
    @State private var backupError = ""
    @State private var importedCount = 0

    var body: some View {
        NavigationStack {
            List {
                if !library.pinnedPlaylists.isEmpty || !library.pinnedTracks.isEmpty {
                    Section("Закреплённое") {
                        ForEach(library.pinnedPlaylists, id: \.self) { pid in
                            if let p = library.playlists.first(where: { $0.id == pid }) {
                                NavigationLink(p.name) { PlaylistDetailView(playlistID: p.id) }
                            }
                        }
                        ForEach(library.pinnedTracks, id: \.self) { tid in
                            if let t = library.track(tid) {
                                TrackRow(track: t, isCurrent: t.id == audio.current?.id, onTap: { playFromLibrary(t) },
                                         onPin: { library.togglePinTrack(t.id) })
                            }
                        }
                    }
                }
                Section("Папки плейлистов") {
                    ForEach(library.folders) { folder in
                        NavigationLink(folder.name) {
                            FolderPlaylistsView(folderName: folder.name)
                        }
                    }
                    Button { showNewFolder = true } label: { Label("Новая папка", systemImage: "folder.badge.plus") }
                }
                Section("Плейлисты") {
                    ForEach(library.realPlaylists) { p in
                        NavigationLink(p.name) { PlaylistDetailView(playlistID: p.id) }
                            .swipeActions {
                                Button("Удалить", role: .destructive) { library.deletePlaylist(p.id) }
                                Button(library.pinnedPlaylists.contains(p.id) ? "Открепить" : "Закрепить") { library.togglePin(p.id) }
                            }
                    }
                    Button { showNew = true } label: { Label("Новый плейлист", systemImage: "plus.circle.fill") }
                    Button { showImport = true } label: { Label("Импорт по ссылке Apple Music", systemImage: "link") }
                }
                Section("Артисты") {
                    let artists = Array(Set(library.libraryTracks.map { $0.artist })).sorted()
                    if artists.isEmpty { Text("Пока пусто").foregroundStyle(.secondary) }
                    else {
                        ForEach(artists, id: \.self) { artist in
                            NavigationLink(artist) { ArtistDetailView(name: artist) }
                        }
                    }
                }
                Section("Альбомы") {
                    let albums = albumsFromLibrary
                    if albums.isEmpty { Text("Пока пусто").foregroundStyle(.secondary) }
                    else {
                        ForEach(albums, id: \.collectionID) { album in
                            NavigationLink(album.title) { AlbumDetailView(album: album, titleHint: album.title, artistHint: album.artist) }
                        }
                    }
                }
                Section("Треки") {
                    if library.libraryTracks.isEmpty { Text("Пока нет треков. Найдите в Поиске или импортируйте файлы.").foregroundStyle(.secondary) }
                    else {
                        ForEach(library.libraryTracks) { t in
                            TrackRow(track: t, isCurrent: t.id == audio.current?.id, onTap: { playFromLibrary(t) },
                                     onPlayNext: { audio.playNextInQueue(t) }, onAddToQueue: { audio.appendToQueue(t) },
                                     onDownload: { downloadTrack(t) }, onPin: { library.togglePinTrack(t.id) },
                                     onBan: { library.toggleBan(t.id) }, onFavorite: { library.toggleFavorite(t.id) },
                                     isFavorite: library.favorites.contains(t.id), isBanned: library.banned.contains(t.id))
                                .swipeActions {
                                    Button("Удалить из медиатеки", role: .destructive) { library.removeFromLibrary(t.id) }
                                    Button("Забанен") { library.toggleBan(t.id) }
                                }
                        }
                    }
                }
                Section("Скачанное (офлайн)") {
                    let downloaded = library.libraryTracks.filter { $0.isDownloaded }
                    if downloaded.isEmpty { Text("Нет офлайн-треков").foregroundStyle(.secondary) }
                    else {
                        ForEach(downloaded) { t in TrackRow(track: t, isCurrent: t.id == audio.current?.id, onTap: { playFromLibrary(t) }) }
                    }
                }
                Section("Избранное") {
                    let favs = library.favorites.compactMap { library.track($0) }
                    if favs.isEmpty { Text("Нет избранного").foregroundStyle(.secondary) }
                    else { ForEach(favs) { t in TrackRow(track: t, isCurrent: t.id == audio.current?.id, onTap: { playFromLibrary(t) }) } }
                }
                Section("Файлы и резервная копия") {
                    Button { showImporter = true } label: { Label("Импорт аудио из «Файлов»", systemImage: "square.and.arrow.down") }
                    Button { exportBackup() } label: { Label("Экспорт медиатеки (.musicbackup)", systemImage: "square.and.arrow.up") }
                    Button { showBackupImporter = true } label: { Label("Восстановить из резервной копии", systemImage: "arrow.counterclockwise") }
                    if importedCount > 0 { Text("Импортировано файлов: \(importedCount)").font(.caption).foregroundStyle(.secondary) }
                    if !backupError.isEmpty { Text(backupError).font(.caption).foregroundStyle(.red) }
                    Text("Данные хранятся локально в Documents/OfflineMusic и Application Support — переживают переподпись и обновление поверх.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            .navigationTitle("Медиатека")
            .alert("Новый плейлист", isPresented: $showNew) {
                TextField("Название", text: $newPlaylistName)
                Button("Отмена", role: .cancel) {}
                Button("Создать") { if !newPlaylistName.isEmpty { _ = library.createPlaylist(name: newPlaylistName) }; newPlaylistName = "" }
            }
            .alert("Новая папка", isPresented: $showNewFolder) {
                TextField("Название папки", text: $newFolderName)
                Button("Отмена", role: .cancel) {}
                Button("Создать") { if !newFolderName.isEmpty { _ = library.createFolder(name: newFolderName) }; newFolderName = "" }
            }
            .alert("Вставить ссылку на плейлист", isPresented: $showImport) {
                TextField("https://music.apple.com/…", text: $importText)
                Button("Отмена", role: .cancel) {}
                Button("Импорт") { importPlaylist() }
            }
            .fileImporter(isPresented: $showImporter, allowedContentTypes: [.audio, .mp3, .mpeg4Audio, .wav, .aiff]) { result in
                handleAudioImport(result)
            }
            .fileImporter(isPresented: $showBackupImporter, allowedContentTypes: [.zip, UTType(filenameExtension: "musicbackup") ?? .data]) { result in
                handleBackupImport(result)
            }
            .sheet(isPresented: $showBackupExporter) {
                if let backupURL {
                    ShareSheet(url: backupURL)
                }
            }
        }
    }

    private var albumsFromLibrary: [AlbumSummary] {
        var map: [Int: AlbumSummary] = [:]
        for t in library.libraryTracks {
            if let cid = t.collectionID, let album = t.album {
                if map[cid] == nil { map[cid] = AlbumSummary(collectionID: cid, title: album, artist: t.artist, artworkURL: t.artworkURL) }
            } else if let album = t.album {
                let key = abs(album.hashValue)
                if map[key] == nil { map[key] = AlbumSummary(collectionID: key, title: album, artist: t.artist, artworkURL: t.artworkURL) }
            }
        }
        return Array(map.values).sorted { $0.title < $1.title }
    }

    private func playFromLibrary(_ t: Track) {
        let list = library.libraryTracks
        if let idx = list.firstIndex(where: { $0.id == t.id }) { audio.playQueue(list, startAt: idx, sourceName: "Медиатека") }
    }
    private func importPlaylist() {
        let text = importText.trimmingCharacters(in: .whitespacesAndNewlines); importText = ""
        guard !text.isEmpty, let url = URL(string: text), url.scheme == "https" else { return }
        Task {
            if let id = applePlaylistID(from: url), let tracks = try? await Catalog.lookupAlbum(collectionID: id) {
                await MainActor.run {
                    library.add(tracks)
                    let p = library.createPlaylist(name: "Импортировано")
                    for t in tracks { library.addToPlaylist(p.id, trackID: t.id) }
                }
            }
        }
    }
    private func applePlaylistID(from url: URL) -> Int? {
        for p in url.pathComponents.reversed() { if let n = Int(p) { return n } }
        return nil
    }
    private func downloadTrack(_ t: Track) {
        Task { if let saved = try? await audio.download(t) { library.upsert(saved) } }
    }
    private func handleAudioImport(_ result: Result<URL, Error>) {
        guard case .success(let url) = result else { return }
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let ext = url.pathExtension.isEmpty ? "m4a" : url.pathExtension
        let fileName = "\(url.deletingPathExtension().lastPathComponent).\(ext)"
        let dest = AudioEngine.offlineDir().appendingPathComponent(fileName)
        do {
            if FileManager.default.fileExists(atPath: dest.path) { try FileManager.default.removeItem(at: dest) }
            try FileManager.default.copyItem(at: url, to: dest)
            let asset = AVAsset(url: dest)
            let dur = CMTimeGetSeconds(asset.duration)
            let title = url.deletingPathExtension().lastPathComponent
            let t = Track.imported(fileName: fileName, title: title, artist: "Локальный файл", duration: dur.isFinite ? dur : 0)
            library.upsert(t)
            importedCount += 1
        } catch {
            backupError = "Не удалось импортировать: \(error.localizedDescription)"
        }
    }
    private func exportBackup() {
        do {
            backupURL = try BackupManager.makeBackupURL(library: library)
            showBackupExporter = true
        } catch {
            backupError = "Экспорт не удался: \(error.localizedDescription)"
        }
    }
    private func handleBackupImport(_ result: Result<URL, Error>) {
        guard case .success(let url) = result else { return }
        do {
            try BackupManager.restore(from: url, library: library)
            backupError = ""
        } catch {
            backupError = "Не удалось восстановить архив (нужен .musicbackup, созданный этим приложением)."
        }
    }
}

struct ShareSheet: UIViewControllerRepresentable {
    let url: URL
    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: [url], applicationActivities: nil)
    }
    func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {}
}

struct FolderPlaylistsView: View {
    var folderName: String
    @EnvironmentObject var library: LibraryStore
    @State private var newName = ""
    @State private var showNew = false
    var body: some View {
        List {
            ForEach(library.playlists(inFolder: folderName)) { p in
                NavigationLink(p.name) { PlaylistDetailView(playlistID: p.id) }
            }
            Button { showNew = true } label: { Label("Новый плейлист в папке", systemImage: "plus.circle.fill") }
        }
        .navigationTitle(folderName)
        .alert("Новый плейлист", isPresented: $showNew) {
            TextField("Название", text: $newName)
            Button("Отмена", role: .cancel) {}
            Button("Создать") { if !newName.isEmpty { _ = library.createPlaylist(name: newName, folder: folderName) }; newName = "" }
        }
    }
}

struct PlaylistDetailView: View {
    let playlistID: UUID
    @EnvironmentObject var audio: AudioEngine
    @EnvironmentObject var library: LibraryStore
    @State private var renaming = ""
    @State private var showRename = false
    private var playlist: Playlist? { library.playlists.first { $0.id == playlistID } }
    var body: some View {
        Group {
            if let p = playlist {
                List {
                    Section {
                        HStack(spacing: 12) {
                            Button {
                                let all = p.trackIDs.compactMap { library.track($0) }
                                if !all.isEmpty { audio.playQueue(all, startAt: 0, sourceName: p.name) }
                            } label: { Label("Играть", systemImage: "play.fill") }.buttonStyle(.borderedProminent)
                            Button { audio.shuffle = true } label: { Label("Шаффл", systemImage: "shuffle") }.buttonStyle(.bordered)
                            Button { showRename = true } label: { Label("Переименовать", systemImage: "pencil") }.font(.caption)
                        }
                    }
                    Section("Треки — \(p.trackIDs.count)") {
                        ForEach(p.trackIDs.compactMap { library.track($0) }) { t in
                            TrackRow(track: t, isCurrent: t.id == audio.current?.id,
                                     onTap: {
                                         let all = p.trackIDs.compactMap { library.track($0) }
                                         if let i = all.firstIndex(where: { $0.id == t.id }) { audio.playQueue(all, startAt: i, sourceName: p.name) }
                                     },
                                     onPlayNext: { audio.playNextInQueue(t) },
                                     onAddToQueue: { audio.appendToQueue(t) },
                                     onDownload: { downloadTrack(t) },
                                     onPin: { library.togglePinTrack(t.id) },
                                     onBan: { library.toggleBan(t.id) },
                                     onFavorite: { library.toggleFavorite(t.id) },
                                     isFavorite: library.favorites.contains(t.id),
                                     isBanned: library.banned.contains(t.id))
                                .swipeActions {
                                    Button("Убрать", role: .destructive) { library.removeFromPlaylist(p.id, trackID: t.id) }
                                }
                        }
                        .onMove { from, to in library.moveInPlaylist(p.id, from: from, to: to) }
                    }
                }
                .navigationTitle(p.name)
                .alert("Переименовать плейлист", isPresented: $showRename) {
                    TextField("Название", text: $renaming)
                    Button("Отмена", role: .cancel) {}
                    Button("Сохранить") { library.renamePlaylist(p.id, to: renaming) }
                }
            } else {
                Text("Плейлист не найден").foregroundStyle(.secondary)
            }
        }
    }
    private func downloadTrack(_ t: Track) {
        Task { if let saved = try? await audio.download(t) { library.upsert(saved) } }
    }
}

// MARK: - Поиск

struct SearchView: View {
    @EnvironmentObject var audio: AudioEngine
    @EnvironmentObject var library: LibraryStore
    @State private var query = ""
    @State private var results: [Track] = []
    @State private var albums: [AlbumSummary] = []
    @State private var artists: [ArtistSummary] = []
    @State private var searching = false
    @State private var task: Task<Void, Never>?
    @State private var category = 0 // 0 Все · треки, 1 Альбомы, 2 Исполнители

    var body: some View {
        NavigationStack {
            Group {
                if query.isEmpty {
                    List {
                        if !library.searchHistory.isEmpty {
                            Section("Недавние запросы") {
                                ForEach(library.searchHistory, id: \.self) { q in
                                    Button { query = q } label: { Label(q, systemImage: "clock.arrow.circlepath") }
                                }
                                Button("Очистить историю", role: .destructive) { library.clearSearchHistory() }
                            }
                        }
                        Section("Категории") {
                            Text("Треки · Альбомы · Исполнители — переключите вкладку под поиском после ввода запроса.")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    .listStyle(.plain)
                } else if searching && results.isEmpty && albums.isEmpty && artists.isEmpty {
                    VStack(spacing: 12) { ProgressView(); Text("Ищем…").foregroundStyle(.secondary) }
                } else if results.isEmpty && albums.isEmpty && artists.isEmpty {
                    ContentUnavailableView("Ничего не найдено", systemImage: "magnifyingglass", description: Text("Попробуйте другое название"))
                } else {
                    VStack(spacing: 0) {
                        Picker("Категория", selection: $category) {
                            Text("Треки").tag(0); Text("Альбомы").tag(1); Text("Исполнители").tag(2)
                        }
                        .pickerStyle(.segmented).padding(.horizontal).padding(.vertical, 8)
                        List {
                            if category == 0 {
                                ForEach(results) { t in
                                    TrackRow(track: t, isCurrent: t.id == audio.current?.id,
                                             onTap: { play(t) },
                                             onPlayNext: { audio.playNextInQueue(t) },
                                             onPlayAfter: { audio.appendToQueue(t) },
                                             onAddToQueue: { audio.appendToQueue(t) },
                                             onDownload: { downloadTrack(t) },
                                             onPin: { library.togglePinTrack(t.id) },
                                             onBan: { library.toggleBan(t.id) },
                                             onFavorite: { library.toggleFavorite(t.id) },
                                             isFavorite: library.favorites.contains(t.id),
                                             isBanned: library.banned.contains(t.id))
                                }
                            } else if category == 1 {
                                ForEach(albums, id: \.collectionID) { album in
                                    NavigationLink {
                                        AlbumDetailView(album: album, titleHint: album.title, artistHint: album.artist)
                                    } label: {
                                        HStack(spacing: 12) {
                                            ArtworkView(url: URL(string: (album.artworkURL ?? "").replacingOccurrences(of: "100x100bb.jpg", with: "600x600bb.jpg")), size: 52)
                                            VStack(alignment: .leading) { Text(album.title).lineLimit(1); Text(album.artist).font(.caption).foregroundStyle(.secondary) }
                                        }
                                    }
                                }
                            } else {
                                ForEach(artists) { artist in
                                    NavigationLink {
                                        ArtistDetailView(name: artist.name)
                                    } label: {
                                        HStack(spacing: 12) {
                                            Image(systemName: "person.circle.fill").font(.title2).foregroundStyle(.secondary)
                                            Text(artist.name)
                                        }
                                    }
                                }
                            }
                        }
                        .listStyle(.plain)
                    }
                }
            }
            .navigationTitle("Поиск")
            .searchable(text: $query, prompt: "Треки, альбомы, исполнители")
            .onChange(of: query) { _, q in scheduleSearch(q) }
            .onSubmit {
                let t = query.trimmingCharacters(in: .whitespaces)
                if !t.isEmpty { library.addSearchHistory(t) }
            }
        }
    }
    private func scheduleSearch(_ q: String) {
        task?.cancel()
        let trimmed = q.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { results = []; albums = []; artists = []; searching = false; return }
        searching = true
        task = Task {
            try? await Task.sleep(nanoseconds: 450_000_000)
            guard !Task.isCancelled else { return }
            var found = (try? await Catalog.searchSongs(query: trimmed)) ?? []
            if found.isEmpty { found = await DeezerAPI.searchSongs(query: trimmed) }
            let alb = (try? await Catalog.searchAlbums(query: trimmed, limit: 20)) ?? []
            let art = (try? await Catalog.searchArtists(query: trimmed, limit: 20)) ?? []
            guard !Task.isCancelled else { return }
            await MainActor.run { results = found; albums = alb; artists = art; searching = false; library.add(found) }
        }
    }
    private func play(_ t: Track) {
        library.add(results)
        library.addSearchHistory(query)
        if let i = results.firstIndex(where: { $0.id == t.id }) { audio.playQueue(results, startAt: i, sourceName: query.isEmpty ? "Поиск" : query) }
    }
    private func downloadTrack(_ t: Track) {
        Task { if let s = try? await audio.download(t) { library.upsert(s) } }
    }
}

// MARK: - Настройки

struct SettingsView: View {
    @EnvironmentObject var audio: AudioEngine
    @EnvironmentObject var library: LibraryStore
    @AppStorage("musicapp.storefront") private var storefront: String = "ru"
    @State private var instancesText: String = ""
    @State private var pipedText: String = ""
    @State private var jamendoID: String = ""
    @State private var savedNote = false

    var body: some View {
        NavigationStack {
            Form {
                Section("Каталог") {
                    Picker("Витрина iTunes", selection: $storefront) {
                        Text("Россия (RU)").tag("ru"); Text("США (US)").tag("us")
                        Text("Япония (JP)").tag("jp"); Text("Корея (KR)").tag("kr")
                        Text("Тайвань (TW)").tag("tw"); Text("Гонконг (HK)").tag("hk")
                    }
                    Text("JP/KR/TW/HK дают оригинальные названия для азиатских релизов.").font(.caption).foregroundStyle(.secondary)
                }
                Section("Зеркала звука (без пересборки)") {
                    Text("Invidious — по одному хосту на строку").font(.caption).foregroundStyle(.secondary)
                    TextEditor(text: $instancesText).frame(height: 90).font(.footnote).autocorrectionDisabled()
                    Text("Piped — по одному хосту на строку").font(.caption).foregroundStyle(.secondary)
                    TextEditor(text: $pipedText).frame(height: 70).font(.footnote).autocorrectionDisabled()
                    TextField("Jamendo client_id (необязательно)", text: $jamendoID)
                        .autocorrectionDisabled().textInputAutocapitalization(.never)
                    Button("Сохранить зеркала") { saveMirrors() }
                    if savedNote { Text("Сохранено. Применится со следующего воспроизведения.").font(.caption).foregroundStyle(.green) }
                }
                Section("Аудио по умолчанию") {
                    Toggle("Sound Check", isOn: $audio.soundCheckEnabled)
                    Toggle("Пространственное звучание", isOn: $audio.spatialEnabled)
                    Toggle("AutoMix", isOn: $audio.automixEnabled)
                    VStack(alignment: .leading) {
                        Text("Crossfade: \(Int(audio.crossfadeSeconds)) сек").font(.subheadline)
                        Slider(value: $audio.crossfadeSeconds, in: 0...12, step: 1)
                    }
                    Picker("Эквалайзер", selection: $audio.eqPreset) {
                        ForEach(EQPreset.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                    }
                }
                Section("Интеграции") {
                    Text("Siri / Spotlight / Быстрые команды: «Сыграй мою волну», «Открой Вечеринку», «Авторежим» (App Intents). Ссылки: musicapp://play?q=…, musicapp://wave, musicapp://party, musicapp://automode, musicapp://import?url=…")
                        .font(.caption).foregroundStyle(.secondary)
                    Text("Bluetooth-магнитола и экран блокировки получают метаданные, обложку и кнопки через MPNowPlayingInfoCenter / MPRemoteCommandCenter — работает без платного CarPlay.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Section("О приложении") {
                    LabeledContent("Версия", value: "1.0.0")
                    LabeledContent("Хранилище", value: "Documents + Application Support")
                    Text("Полностью локальное приложение: без собственного бэкенда, своё хранилище переживает переподпись по бесплатной подписке Apple ID.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            .navigationTitle("Настройки")
            .onAppear { loadSettings() }
        }
    }
    private func loadSettings() {
        instancesText = StreamResolver.instances.joined(separator: "\n")
        pipedText = StreamResolver.pipedInstances.joined(separator: "\n")
        jamendoID = UserDefaults.standard.string(forKey: "musicapp.jamendo") ?? ""
    }
    private func saveMirrors() {
        let inv = instancesText.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        let pip = pipedText.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        UserDefaults.standard.set(inv, forKey: "musicapp.instances")
        UserDefaults.standard.set(pip, forKey: "musicapp.piped")
        UserDefaults.standard.set(jamendoID.trimmingCharacters(in: .whitespaces), forKey: "musicapp.jamendo")
        savedNote = true
    }
}
