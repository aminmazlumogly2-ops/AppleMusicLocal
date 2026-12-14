import SwiftUI

enum RecommendationEngine {
    /// «Моя волна»: семена — вкусы (история/лайки/частота минус баны),
    /// добиваем запросами похожих артистов из каталога.
    static func myWave(library: LibraryStore) async -> [Track] {
        var out: [Track] = []
        var seen = Set<String>()
        for t in library.tasteTracks.prefix(8) {
            if seen.insert(t.id).inserted { out.append(t) }
        }
        let seedArtists = Array(Set(library.tasteTracks.prefix(6).map { $0.artist })).prefix(3)
        for artist in seedArtists {
            let found = (try? await Catalog.searchSongs(query: artist, limit: 15)) ?? []
            for t in found where !library.banned.contains(t.id) && seen.insert(t.id).inserted {
                out.append(t)
                if out.count >= 30 { break }
            }
            if out.count >= 30 { break }
        }
        if out.isEmpty {
            out = (try? await Catalog.chartSongs(limit: 20)) ?? []
        }
        return out.shuffled()
    }

    static func moodTracks(query: String) async -> [Track] {
        let q = query.lowercased()
        let map: [(keys: [String], term: String)] = [
            (["энерг", "бодр", "спорт", "движ"], "upbeat pop energetic"),
            (["груст", "печал", "тоск", "меланхол"], "sad melancholy indie"),
            (["расслаб", "спокой", "отдых", "вечер", "ноч"], "chill lounge calm"),
            (["любов", "романт"], "love romantic ballad"),
            (["рок", "драйв", "агресс"], "rock energetic"),
            (["классик"], "classical instrumental"),
            (["хип", "рэп", "rap", "хип-хоп"], "hip hop rap"),
            (["электрон", "танц", "клуб", "edm", "house"], "electronic dance house"),
            (["джаз", "jazz"], "jazz"),
            (["фолк", "акуст"], "folk acoustic"),
        ]
        var term = query
        for entry in map where entry.keys.contains(where: { q.contains($0) }) { term = entry.term; break }
        var tracks = (try? await Catalog.searchSongs(query: term, limit: 30)) ?? []
        if tracks.isEmpty { tracks = await DeezerAPI.searchSongs(query: term) }
        return tracks
    }
}

struct HomeView: View {
    @EnvironmentObject var audio: AudioEngine
    @EnvironmentObject var library: LibraryStore
    @State private var waveWorking = false
    @State private var moodText = ""
    @State private var moodWorking = false
    @State private var showCar = false
    @State private var chart: [Track] = []
    @State private var concertEvents: [MBEvent] = []
    @State private var concertArtist = ""

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Button {
                        Task { await playWave() }
                    } label: {
                        HStack(spacing: 14) {
                            Image(systemName: "waveform.path.ecg").font(.title).foregroundStyle(.white)
                            VStack(alignment: .leading, spacing: 3) {
                                Text("Моя волна").font(.headline).foregroundStyle(.white)
                                Text(waveWorking ? "Собираем по вашим вкусам…" : "Бесконечная подборка по истории, лайкам и похожим артистам")
                                    .font(.caption).foregroundStyle(.white.opacity(0.85))
                            }
                            Spacer()
                            if waveWorking { ProgressView().tint(.white) }
                            else { Image(systemName: "play.circle.fill").font(.title2).foregroundStyle(.white) }
                        }
                        .padding()
                        .background(LinearGradient(colors: [Color(red: 1.0, green: 0.18, blue: 0.33), Color(red: 0.98, green: 0.14, blue: 0.23), Color(red: 1.0, green: 0.22, blue: 0.37)], startPoint: .topLeading, endPoint: .bottomTrailing))
                        .clipShape(RoundedRectangle(cornerRadius: 16))
                    }
                    .buttonStyle(.plain)
                    .listRowInsets(EdgeInsets(top: 8, leading: 16, bottom: 8, trailing: 16))
                    .listRowBackground(Color.clear)
                }

                Section("Быстрый старт") {
                    Button { showCar = true } label: { Label("Авторежим", systemImage: "car.fill") }
                    if !library.pinnedPlaylists.isEmpty || !library.pinnedTracks.isEmpty {
                        Text("Закреплённое: \(library.pinnedPlaylists.count) плейлистов, \(library.pinnedTracks.count) треков").font(.caption).foregroundStyle(.secondary)
                    }
                }

                Section("Генератор плейлиста") {
                    TextField("Настроение, жанр или запрос… например: грустная вечерняя музыка", text: $moodText, axis: .vertical)
                        .lineLimit(1...3)
                    HStack(spacing: 8) {
                        ForEach(["энергичная", "грустная", "вечерняя", "рок", "хип-хоп"], id: \.self) { mood in
                            Button(mood) { moodText = mood }
                                .font(.caption).padding(.horizontal, 10).padding(.vertical, 5)
                                .background(Color.secondary.opacity(0.15)).clipShape(Capsule())
                        }
                    }
                    Button {
                        Task { await generateMood() }
                    } label: {
                        if moodWorking { HStack { ProgressView(); Text("Собираем…") } }
                        else { Label("Собрать плейлист", systemImage: "wand.and.stars") }
                    }
                    .disabled(moodText.trimmingCharacters(in: .whitespaces).isEmpty || moodWorking)
                }

                if !library.recentTracks.isEmpty {
                    Section("Недавно прослушанное") {
                        ForEach(Array(library.recentTracks.prefix(8))) { t in
                            TrackRow(track: t, isCurrent: t.id == audio.current?.id, onTap: {
                                playList(library.recentTracks, t)
                            }, onPlayNext: { audio.playNextInQueue(t) }, onAddToQueue: { audio.appendToQueue(t) },
                               onDownload: { downloadTrack(t) })
                        }
                    }
                }

                Section("Replay — ваша статистика") {
                    replayRows
                }

                if let topArtist = library.topArtists.first {
                    Section("Концерты") {
                        Text("Ближайшее у исполнителя \(topArtist.name) (MusicBrainz):").font(.caption).foregroundStyle(.secondary)
                        if concertEvents.isEmpty {
                            Text("Пока пусто — афиша подгрузится по топ-артисту.").font(.caption).foregroundStyle(.secondary)
                        } else {
                            ForEach(concertEvents.prefix(5)) { ev in
                                NavigationLink(ev.name ?? "Концерт") {
                                    ArtistDetailView(name: concertArtist.isEmpty ? topArtist.name : concertArtist)
                                }
                                .font(.subheadline)
                                if let d = ev.date { Text(d).font(.caption).foregroundStyle(.secondary) }
                            }
                        }
                        NavigationLink("Все концерты \(topArtist.name)") { ArtistDetailView(name: topArtist.name) }
                    }
                }

                if !chart.isEmpty {
                    Section("Популярное сейчас") {
                        ForEach(chart) { t in
                            TrackRow(track: t, isCurrent: t.id == audio.current?.id, onTap: { playList(chart, t) },
                                     onPlayNext: { audio.playNextInQueue(t) }, onAddToQueue: { audio.appendToQueue(t) },
                                     onDownload: { downloadTrack(t) })
                        }
                    }
                }
            }
            .navigationTitle("Главная")
            .task { await loadHome() }
            .refreshable { await loadHome() }
            .fullScreenCover(isPresented: $showCar) { CarModeView(audio: audio) }
        }
    }

    @ViewBuilder private var replayRows: some View {
        if library.playSeconds.isEmpty && library.topTracks.isEmpty {
            Text("Пока нет статистики — послушайте что-нибудь.").foregroundStyle(.secondary)
        } else {
            LabeledContent("Всего минут", value: "\(Int(library.totalMinutes))")
            if let top = library.topTracks.first {
                LabeledContent("Топ-трек", value: "\(top.artist) — \(top.title)")
            }
            if let top = library.topArtists.first {
                LabeledContent("Топ-артист", value: "\(top.name) (\(top.count))")
            }
            if let top = library.topGenres.first {
                LabeledContent("Топ-жанр", value: top.name)
            }
            NavigationLink("Вся статистика Replay") {
                ReplayDetailView()
            }
        }
    }

    private func loadHome() async {
        if let c = try? await Catalog.chartSongs(limit: 15) {
            await MainActor.run { chart = c; library.add(c) }
        }
        if let top = library.topArtists.first {
            concertArtist = top.name
            concertEvents = await ConcertsAPI.events(forArtistName: top.name)
        }
    }
    private func playWave() async {
        waveWorking = true
        let tracks = await RecommendationEngine.myWave(library: library)
        await MainActor.run {
            waveWorking = false
            guard !tracks.isEmpty else { return }
            library.add(tracks)
            audio.playQueue(tracks, startAt: 0, sourceName: "Моя волна")
        }
    }
    private func generateMood() async {
        moodWorking = true
        let tracks = await RecommendationEngine.moodTracks(query: moodText)
        await MainActor.run {
            moodWorking = false
            guard !tracks.isEmpty else { return }
            library.add(tracks)
            let p = library.createPlaylist(name: moodText.isEmpty ? "По настроению" : "Настроение: \(moodText)")
            for t in tracks { library.addToPlaylist(p.id, trackID: t.id) }
            audio.playQueue(tracks, startAt: 0, sourceName: p.name)
        }
    }
    private func playList(_ list: [Track], _ t: Track) {
        library.add(list)
        if let i = list.firstIndex(where: { $0.id == t.id }) { audio.playQueue(list, startAt: i, sourceName: "Главная") }
    }
    private func downloadTrack(_ t: Track) {
        Task { if let s = try? await audio.download(t) { library.upsert(s) } }
    }
}

struct ReplayDetailView: View {
    @EnvironmentObject var library: LibraryStore
    var body: some View {
        List {
            Section("Итого") {
                LabeledContent("Минут прослушано", value: "\(Int(library.totalMinutes))")
                LabeledContent("Треков сыграно", value: "\(library.playCounts.values.reduce(0, +))")
            }
            if !library.topTracks.isEmpty {
                Section("Топ-треки") {
                    ForEach(Array(library.topTracks.enumerated()), id: \.element.id) { i, t in
                        HStack(spacing: 12) {
                            Text("\(i + 1)").font(.headline).frame(width: 24)
                            ArtworkView(url: t.artwork600, size: 44)
                            VStack(alignment: .leading) { Text(t.title).lineLimit(1); Text(t.artist).font(.caption).foregroundStyle(.secondary) }
                            Spacer()
                            Text("\(library.playCounts[t.id] ?? 0)×").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
            }
            if !library.topArtists.isEmpty {
                Section("Топ-артисты") {
                    ForEach(Array(library.topArtists.enumerated()), id: \.offset) { i, a in
                        LabeledContent("\(i + 1). \(a.name)", value: "\(a.count)")
                    }
                }
            }
            if !library.topGenres.isEmpty {
                Section("Топ-жанры") {
                    ForEach(Array(library.topGenres.enumerated()), id: \.offset) { i, g in
                        LabeledContent("\(i + 1). \(g.name)", value: "\(g.count)")
                    }
                }
            }
        }
        .navigationTitle("Replay")
    }
}
