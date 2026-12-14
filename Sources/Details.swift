import SwiftUI

struct GradientHeader: View {
    let url: URL?
    var title: String
    var subtitle: String
    @State private var colors: [Color] = [Color(white: 0.2), Color(white: 0.1)]
    var body: some View {
        ZStack {
            LinearGradient(colors: colors, startPoint: .top, endPoint: .bottom).ignoresSafeArea(edges: .top)
                .artworkColors(url, $colors)
            VStack(spacing: 12) {
                ArtworkView(url: url, size: 190).shadow(radius: 20, y: 10)
                Text(title).font(.title.weight(.bold)).multilineTextAlignment(.center).lineLimit(2)
                Text(subtitle).font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center)
            }
            .padding(.vertical, 20).padding(.horizontal)
        }
    }
}

struct AlbumDetailView: View {
    var album: AlbumSummary? = nil
    var titleHint: String = ""
    var artistHint: String = ""
    @EnvironmentObject var audio: AudioEngine
    @EnvironmentObject var library: LibraryStore
    @State private var tracks: [Track] = []
    @State private var loading = true

    var body: some View {
        Group {
            if loading {
                VStack(spacing: 12) { ProgressView(); Text("Загружаем альбом…").foregroundStyle(.secondary) }
            } else if tracks.isEmpty {
                ContentUnavailableView("Альбом не найден", systemImage: "music.note", description: Text("Попробуйте обновить"))
            } else {
                List {
                    Section {
                        GradientHeader(url: tracks.first?.artwork600, title: album?.title ?? titleHint, subtitle: tracks.first?.artist ?? artistHint)
                            .listRowInsets(EdgeInsets())
                    }
                    Section {
                        HStack(spacing: 12) {
                            Button { play(at: 0) } label: { Label("Играть", systemImage: "play.fill") }
                                .buttonStyle(.borderedProminent)
                            Button { audio.shuffle = true; play(at: 0) } label: { Label("Шаффл", systemImage: "shuffle") }
                                .buttonStyle(.bordered)
                        }
                    }
                    Section("Треки") {
                        ForEach(tracks) { t in
                            TrackRow(track: t, isCurrent: t.id == audio.current?.id,
                                     onTap: { play(track: t) },
                                     onPlayNext: { audio.playNextInQueue(t) },
                                     onAddToQueue: { audio.appendToQueue(t) },
                                     onDownload: { downloadTrack(t) },
                                     onPin: { library.togglePinTrack(t.id) },
                                     onBan: { library.toggleBan(t.id) },
                                     onFavorite: { library.toggleFavorite(t.id) },
                                     isFavorite: library.favorites.contains(t.id),
                                     isBanned: library.banned.contains(t.id))
                        }
                    }
                }
                .listStyle(.plain)
            }
        }
        .navigationTitle(album?.title ?? titleHint)
        .navigationBarTitleDisplayMode(.inline)
        .task { await load() }
    }
    private func load() async {
        loading = true
        var found: [Track] = []
        if let album {
            found = (try? await Catalog.lookupAlbum(collectionID: album.collectionID)) ?? []
        }
        if found.isEmpty {
            let q = "\(artistHint) \(titleHint)"
            let all = (try? await Catalog.searchSongs(query: q, limit: 40)) ?? []
            found = all.filter { ($0.album ?? "").lowercased() == titleHint.lowercased() }
            if found.isEmpty { found = all }
        }
        await MainActor.run { tracks = found; library.add(found); loading = false }
    }
    private func play(track: Track) {
        if let i = tracks.firstIndex(where: { $0.id == track.id }) { play(at: i) }
    }
    private func play(at i: Int) {
        guard tracks.indices.contains(i) else { return }
        library.add(tracks)
        audio.playQueue(tracks, startAt: i, sourceName: album?.title ?? titleHint)
    }
    private func downloadTrack(_ t: Track) {
        Task { if let s = try? await audio.download(t) { library.upsert(s) } }
    }
}

struct ArtistDetailView: View {
    var name: String
    @EnvironmentObject var audio: AudioEngine
    @EnvironmentObject var library: LibraryStore
    @State private var tracks: [Track] = []
    @State private var events: [MBEvent] = []
    @State private var loading = true
    @State private var concertsLoading = false

    var body: some View {
        List {
            Section {
                GradientHeader(url: tracks.first?.artwork600, title: name, subtitle: "Исполнитель")
                    .listRowInsets(EdgeInsets())
            }
            Section {
                HStack(spacing: 12) {
                    Button { if !tracks.isEmpty { audio.playQueue(tracks, startAt: 0, sourceName: name) } } label: { Label("Играть", systemImage: "play.fill") }
                        .buttonStyle(.borderedProminent).disabled(tracks.isEmpty)
                    Button { if !tracks.isEmpty { audio.shuffle = true; audio.playQueue(tracks, startAt: 0, sourceName: name) } } label: { Label("Шаффл", systemImage: "shuffle") }
                        .buttonStyle(.bordered).disabled(tracks.isEmpty)
                }
            }
            if loading {
                Section { HStack { ProgressView(); Text("Загружаем песни…").foregroundStyle(.secondary) } }
            } else if !tracks.isEmpty {
                Section("Популярные песни") {
                    ForEach(tracks) { t in
                        TrackRow(track: t, isCurrent: t.id == audio.current?.id,
                                 onTap: {
                                     library.add(tracks)
                                     if let i = tracks.firstIndex(where: { $0.id == t.id }) { audio.playQueue(tracks, startAt: i, sourceName: name) }
                                 },
                                 onPlayNext: { audio.playNextInQueue(t) },
                                 onAddToQueue: { audio.appendToQueue(t) },
                                 onDownload: { downloadTrack(t) },
                                 onPin: { library.togglePinTrack(t.id) },
                                 onBan: { library.toggleBan(t.id) },
                                 onFavorite: { library.toggleFavorite(t.id) },
                                 isFavorite: library.favorites.contains(t.id),
                                 isBanned: library.banned.contains(t.id))
                    }
                }
            }
            Section("Концерты") {
                if concertsLoading {
                    HStack { ProgressView(); Text("Ищем концерты в MusicBrainz…").foregroundStyle(.secondary) }
                } else if events.isEmpty {
                    Text("Предстоящих концертов не найдено").foregroundStyle(.secondary)
                } else {
                    ForEach(events) { ev in
                        VStack(alignment: .leading, spacing: 4) {
                            Text(ev.name ?? "Концерт").font(.body.weight(.medium))
                            HStack(spacing: 6) {
                                if let d = ev.date { Text(d) }
                                if let area = ev.area?.name { Text("· \(area)") }
                            }.font(.caption).foregroundStyle(.secondary)
                            if let s = ev.setlist, !s.isEmpty { Text(s).font(.caption2).foregroundStyle(.secondary).lineLimit(3) }
                        }
                        .padding(.vertical, 2)
                    }
                }
            }
        }
        .listStyle(.plain)
        .navigationTitle(name)
        .navigationBarTitleDisplayMode(.inline)
        .task {
            tracks = (try? await Catalog.searchSongs(query: name, limit: 30)) ?? []
            library.add(tracks)
            loading = false
            concertsLoading = true
            events = await ConcertsAPI.events(forArtistName: name)
            concertsLoading = false
        }
    }
    private func downloadTrack(_ t: Track) {
        Task { if let s = try? await audio.download(t) { library.upsert(s) } }
    }
}
