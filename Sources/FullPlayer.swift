import SwiftUI
import UIKit

struct FullPlayerView: View {
    @ObservedObject var audio: AudioEngine
    @EnvironmentObject var library: LibraryStore
    @Environment(\.dismiss) private var dismiss
    @State private var colors: [Color] = [Color(white: 0.15), Color(white: 0.08), Color(white: 0.04)]
    @State private var showLyrics = false
    @State private var showQueue = false
    @State private var lyrics: [LyricLine] = []
    @State private var plainLyrics: String?
    @State private var manualLyricsText = ""
    @State private var showManualLyrics = false
    @State private var scrubbing = false
    @State private var scrubValue = 0.0
    @State private var presentParty = false
    @State private var presentCar = false
    @State private var presentEQ = false
    @State private var presentHaptics = false
    @State private var presentSing = false
    @State private var lyricsMode: LyricsMode = .original
    @State private var translatedTexts: [String]? = nil
    @State private var pronunciationTexts: [String]? = nil
    @ObservedObject private var haptics = HapticsEngine.shared
    @AppStorage("deviceVolume") private var volume: Double = 0.7

    var body: some View {
        GeometryReader { geo in
            ZStack {
                LinearGradient(colors: colors, startPoint: .top, endPoint: .bottom).ignoresSafeArea()
                    .artworkColors(audio.current?.artwork600, $colors)
                if geo.size.width > geo.size.height && showLyrics {
                    landscapeLyrics
                } else {
                    portraitContent
                }
            }
        }
        .sheet(isPresented: $showQueue) { QueueView(audio: audio) }
        .sheet(isPresented: $presentParty) { PartyView(audio: audio) }
        .fullScreenCover(isPresented: $presentCar) { CarModeView(audio: audio) }
        .sheet(isPresented: $presentEQ) { EQSheetView(audio: audio) }
        .sheet(isPresented: $presentHaptics) { HapticsSheetView(haptics: haptics) }
        .sheet(isPresented: $presentSing) { SingSheetView(audio: audio, lines: lyrics) }
        .sheet(isPresented: $showManualLyrics) { manualLyricsEditor }
        .onAppear { loadLyrics() }
        .onChange(of: audio.current?.id) { _, _ in lyricsMode = .original; loadLyrics() }
        .onChange(of: lyricsMode) { _, _ in applyLyricsMode() }
    }

    private var landscapeLyrics: some View {
        ZStack {
            if let url = audio.current?.artwork600 {
                ArtworkView(url: url, size: 600).blur(radius: 40).opacity(0.55).ignoresSafeArea()
            }
            VStack(spacing: 12) {
                HStack {
                    Button { dismiss() } label: { Image(systemName: "chevron.down").font(.title3).foregroundStyle(.white) }
                    Spacer()
                    Text(audio.current?.title ?? "").font(.headline).foregroundStyle(.white).lineLimit(1)
                    Spacer()
                    Button { showLyrics = false } label: { Image(systemName: "photo").font(.title3).foregroundStyle(.white) }
                }.padding()
                LyricsView(lines: lyrics, plain: plainLyrics, currentTime: audio.currentTime, displayTexts: displayTexts)
                    .frame(maxHeight: .infinity)
                controlsRow
                    .padding(.bottom, 12)
            }
        }
    }

    private var portraitContent: some View {
        VStack(spacing: 0) {
            HStack {
                Button { dismiss() } label: { Image(systemName: "chevron.down").font(.title3).foregroundStyle(.white) }
                Spacer()
                Text(audio.current?.album ?? "").font(.caption).foregroundStyle(.white.opacity(0.8)).lineLimit(1)
                Spacer()
                Button { showQueue.toggle() } label: { Image(systemName: "list.bullet").font(.title3).foregroundStyle(.white) }
            }.padding()

            if showLyrics {
                Picker("Режим текста", selection: $lyricsMode) {
                    ForEach(LyricsMode.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented).padding(.horizontal, 20).padding(.bottom, 4)
                LyricsView(lines: lyrics, plain: plainLyrics, currentTime: audio.currentTime, displayTexts: displayTexts)
                    .frame(maxHeight: .infinity)
                if lyrics.isEmpty && plainLyrics == nil {
                    Button { showManualLyrics = true } label: { Label("Добавить текст вручную", systemImage: "pencil") }
                        .font(.footnote.weight(.medium)).padding(.horizontal, 12).padding(.vertical, 8)
                        .background(.ultraThinMaterial).clipShape(Capsule()).padding(.bottom, 6)
                }
                if let currentLine = currentLyricLineText {
                    ShareLink(item: "«\(currentLine)» — \(audio.current?.artist ?? "") · \(audio.current?.title ?? "")") {
                        Label("Поделиться цитатой", systemImage: "square.and.arrow.up").font(.footnote.weight(.medium))
                    }
                    .padding(.horizontal, 12).padding(.vertical, 8)
                    .background(.ultraThinMaterial).clipShape(Capsule()).padding(.bottom, 6)
                }
            } else {
                ArtworkView(url: audio.current?.artwork600, size: 320)
                    .shadow(radius: 24, y: 12)
                    .scaleEffect(audio.isPlaying ? 1.0 : 0.86)
                    .animation(.easeInOut(duration: 0.35), value: audio.isPlaying)
                    .padding(.vertical, 24)
                    .onTapGesture { showLyrics = true; loadLyrics() }
            }

            if let t = audio.current {
                VStack(alignment: .leading, spacing: 2) {
                    Text(t.title).font(.title2.weight(.bold)).foregroundStyle(.white).lineLimit(2)
                    Text(t.artist).font(.title3).foregroundStyle(.white.opacity(0.7)).lineLimit(1)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 28)
            }

            if !audio.streamChoices.isEmpty && audio.streamChoices.count > 1 {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(audio.streamChoices) { c in
                            Button { Task { await audio.playChoice(c) } } label: {
                                Text(c.title).font(.caption.weight(.medium)).lineLimit(1)
                            }
                            .padding(.horizontal, 10).padding(.vertical, 6)
                            .background(.ultraThinMaterial).clipShape(Capsule())
                        }
                    }.padding(.horizontal, 20)
                }.padding(.top, 8)
            }

            VStack(spacing: 6) {
                Slider(value: Binding(
                    get: { scrubbing ? scrubValue : audio.currentTime },
                    set: { scrubValue = $0 }
                ), in: 0...max(audio.duration, 1), onEditingChanged: { editing in
                    scrubbing = editing
                    if !editing { audio.seek(to: scrubValue) }
                }).accentColor(.white)
                HStack {
                    Text(fmtTime(scrubbing ? scrubValue : audio.currentTime)).font(.caption2).foregroundStyle(.white.opacity(0.7))
                    Spacer()
                    Text("-" + fmtTime(max(0, audio.duration - audio.currentTime))).font(.caption2).foregroundStyle(.white.opacity(0.7))
                }
            }.padding(.horizontal, 28).padding(.top, 12)

            controlsRow.padding(.vertical, 12)

            HStack(spacing: 12) {
                Image(systemName: "speaker.wave.1.fill").foregroundStyle(.white.opacity(0.7)).font(.caption)
                Slider(value: Binding(get: { volume }, set: { volume = $0; audio.volume = Float($0) }), in: 0...1).accentColor(.white)
                Image(systemName: "speaker.wave.3.fill").foregroundStyle(.white.opacity(0.7)).font(.caption)
            }.padding(.horizontal, 28)

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 10) {
                    chipButton(label: showLyrics ? "Обложка" : "Текст", icon: "quote.bubble") { showLyrics.toggle(); if showLyrics { loadLyrics() } }
                    chipButton(label: "EQ: \(audio.eqPreset.rawValue)", icon: "slider.vertical.3") { presentEQ = true }
                    chipButton(label: audio.singEnabled ? "Sing вкл" : "Sing", icon: "mic.fill") { presentSing = true }
                    chipButton(label: "Haptics", icon: "waveform.path.ecg") { presentHaptics = true }
                    chipButton(label: "Вечеринка", icon: "qrcode") { presentParty = true }
                    chipButton(label: "Авто", icon: "car.fill") { presentCar = true }
                }.padding(.horizontal, 16)
            }
            .padding(.vertical, 12).padding(.bottom, 16)

            if let err = audio.errorMessage {
                Text(err).font(.caption).foregroundStyle(.yellow).padding(.bottom, 12).padding(.horizontal)
            }
        }
        .foregroundStyle(.white)
    }

    private var controlsRow: some View {
        HStack(spacing: 36) {
            Button { audio.shuffle.toggle() } label: {
                Image(systemName: "shuffle").font(.title3)
                    .foregroundStyle(audio.shuffle ? Color.accentColor : .white.opacity(0.7))
            }
            Button { audio.previous() } label: { Image(systemName: "backward.fill").font(.largeTitle).foregroundStyle(.white) }
            Button { audio.togglePlayPause() } label: {
                Image(systemName: audio.isPlaying ? "pause.circle.fill" : "play.circle.fill")
                    .font(.system(size: 64)).foregroundStyle(.white)
            }
            Button { audio.next() } label: { Image(systemName: "forward.fill").font(.largeTitle).foregroundStyle(.white) }
            Button { audio.repeatMode = (audio.repeatMode + 1) % 3 } label: {
                Image(systemName: audio.repeatMode == 2 ? "repeat.1" : "repeat").font(.title3)
                    .foregroundStyle(audio.repeatMode > 0 ? Color.accentColor : .white.opacity(0.7))
            }
        }
    }

    private func chipButton(label: String, icon: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(label, systemImage: icon).font(.footnote.weight(.medium))
                .padding(.horizontal, 12).padding(.vertical, 8)
                .background(.ultraThinMaterial).clipShape(Capsule())
        }
    }

    private var displayTexts: [String]? {
        switch lyricsMode {
        case .original: return nil
        case .translation: return translatedTexts
        case .pronunciation: return pronunciationTexts
        }
    }
    private var currentLyricLineText: String? {
        lyrics.last(where: { $0.time <= audio.currentTime + 0.3 })?.text
    }

    private var manualLyricsEditor: some View {
        NavigationStack {
            VStack {
                TextEditor(text: $manualLyricsText)
                    .font(.body).padding()
                Text("Вставьте текст песни. Сохранится офлайн вместе с треком. Синхронные строки начнутся со второй.")
                    .font(.caption).foregroundStyle(.secondary).padding(.horizontal)
            }
            .navigationTitle("Текст песни")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Отмена") { showManualLyrics = false } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Сохранить") {
                        if let id = audio.current?.id {
                            library.lyricsCache[id] = manualLyricsText
                            library.save()
                            plainLyrics = manualLyricsText
                        }
                        showManualLyrics = false
                    }
                }
            }
        }
    }

    private func applyLyricsMode() {
        guard lyricsMode == .pronunciation else { return }
        pronunciationTexts = lyrics.map { LyricsTranslator.transliterate($0.text) }
    }

    private func loadLyrics() {
        guard let t = audio.current else { return }
        // офлайн-кэш медиатеки
        if let cached = library.syncedLyricsCache[t.id] {
            lyrics = cached; plainLyrics = library.lyricsCache[t.id]; return
        }
        if let plain = library.lyricsCache[t.id] {
            plainLyrics = plain; lyrics = []
        }
        Task {
            let r = await LyricsAPI.fetch(title: t.title, artist: t.artist, duration: t.duration)
            await MainActor.run {
                if let r {
                    lyrics = r.synced; plainLyrics = r.plain ?? plainLyrics
                    if !r.synced.isEmpty { library.syncedLyricsCache[t.id] = r.synced }
                    if let p = r.plain { library.lyricsCache[t.id] = p }
                    library.save()
                }
                if lyricsMode == .translation { translateCurrent() }
                if lyricsMode == .pronunciation { applyLyricsMode() }
            }
        }
    }

    private func translateCurrent() {
        let texts = lyrics.map { $0.text }
        guard !texts.isEmpty else { return }
        Task {
            if let translated = await LyricsTranslator.translateLines(texts) {
                await MainActor.run { translatedTexts = translated }
            }
        }
    }
}

struct QueueView: View {
    @ObservedObject var audio: AudioEngine
    @EnvironmentObject var library: LibraryStore
    @Environment(\.dismiss) private var dismiss
    @State private var searchText = ""
    @State private var searchResults: [Track] = []

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                if let cur = audio.current, let idx = audio.queue.firstIndex(where: { $0.id == cur.id }), idx + 1 < audio.queue.count {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Играть далее").font(.caption).foregroundStyle(.secondary)
                        Text("Играть после: \(audio.queue[idx + 1].title)").font(.subheadline.weight(.medium)).lineLimit(1)
                        Text("Источник очереди: \(audio.queueSourceName)").font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal).padding(.vertical, 8)
                }
                TextField("Добавить трек в очередь…", text: $searchText)
                    .textFieldStyle(.roundedBorder).padding(.horizontal)
                    .onSubmit { searchAdd() }
                if !searchResults.isEmpty {
                    List(searchResults) { t in
                        HStack {
                            ArtworkView(url: t.artwork600, size: 40)
                            VStack(alignment: .leading) { Text(t.title).lineLimit(1); Text(t.artist).font(.caption).foregroundStyle(.secondary).lineLimit(1) }
                            Spacer()
                            Button { audio.appendToQueue(t); library.add([t]); searchResults = [] } label: { Image(systemName: "plus.circle.fill") }
                        }
                    }
                    .frame(height: 120).listStyle(.plain)
                }
                List {
                    ForEach(audio.queue, id: \.id) { t in
                        HStack(spacing: 12) {
                            ArtworkView(url: t.artwork600, size: 44)
                            VStack(alignment: .leading) {
                                Text(t.title).lineLimit(1).fontWeight(t.id == audio.current?.id ? .bold : .regular)
                                Text(t.artist).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                            }
                            if t.id == audio.current?.id { Spacer(); Image(systemName: "speaker.wave.2.fill").foregroundStyle(Color.accentColor) }
                        }
                        .onTapGesture {
                            if let i = audio.queue.firstIndex(where: { $0.id == t.id }) { audio.playQueue(audio.queue, startAt: i, sourceName: audio.queueSourceName) }
                            dismiss()
                        }
                    }
                    .onMove { from, to in audio.moveQueue(from: from, to: to) }
                    .onDelete { from in audio.removeFromQueue(at: from) }
                }
            }
            .navigationTitle("Очередь")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) { Button("Готово") { dismiss() } }
                ToolbarItem(placement: .topBarLeading) { Button("Очистить далее") { audio.clearUpcoming() } }
            }
        }
    }
    private func searchAdd() {
        Task {
            let found = (try? await Catalog.searchSongs(query: searchText, limit: 8)) ?? []
            await MainActor.run { searchResults = found }
        }
    }
}
