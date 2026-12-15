import Foundation
import AVFoundation
import MediaPlayer
import UIKit

extension AudioEngine {
    static func offlineDir() -> URL {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let dir = docs.appendingPathComponent("OfflineMusic", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }
    static func streamCacheDir() -> URL {
        let dir = offlineDir().appendingPathComponent("CacheStreams", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    func playQueue(_ tracks: [Track], startAt index: Int, sourceName: String = "Очередь") {
        queue = tracks
        queueSourceName = sourceName
        guard tracks.indices.contains(index) else { return }
        Task { await play(track: tracks[index]) }
    }
    func playSingle(_ track: Track) { playQueue([track], startAt: 0, sourceName: track.album ?? track.title) }

    func playNextInQueue(_ track: Track) {
        if queue.isEmpty { playQueue([track], startAt: 0); return }
        let idx = current.flatMap { c in queue.firstIndex(where: { $0.id == c.id }) } ?? -1
        queue.insert(track, at: max(0, idx + 1))
    }
    func appendToQueue(_ track: Track) { queue.append(track) }
    func removeFromQueue(at offsets: IndexSet) { queue.remove(atOffsets: offsets) }
    func moveQueue(from: IndexSet, to: Int) { queue.move(fromOffsets: from, toOffset: to) }
    func clearUpcoming() {
        guard let cur = current, let i = queue.firstIndex(where: { $0.id == cur.id }) else { queue = []; return }
        queue = Array(queue.prefix(i + 1)); preparedNextToken = nil; preparingNext = false
    }

    func togglePlayPause() {
        if isPlaying { pauseInternal() } else { resumeInternal() }
    }
    func pauseInternal() {
        guard isPlaying else { return }
        basePosition = displayPosition()
        playStartedAt = nil
        activePlayer.pause()
        isPlaying = false
        updateNowPlaying()
    }
    func resumeInternal() {
        guard current != nil, activeFile != nil else { return }
        try? AVAudioSession.sharedInstance().setActive(true)
        if !engine.isRunning { try? engine.start() }
        activePlayer.play()
        playStartedAt = Date()
        isPlaying = true
        updateNowPlaying()
    }
    func displayPosition() -> TimeInterval {
        if isPlaying, let started = playStartedAt {
            return min(duration > 0 ? duration : .greatestFiniteMagnitude, basePosition + Date().timeIntervalSince(started) * TimeInterval(playRate))
        }
        return basePosition
    }

    func next(manual: Bool = true) {
        guard !queue.isEmpty, let cur = current, let i = queue.firstIndex(where: { $0.id == cur.id }) else { return }
        if repeatMode == 2 && !manual { seek(to: 0); return }
        let nxt: Int
        if shuffle && queue.count > 1 {
            var c = queue.indices.randomElement() ?? i
            if c == i { c = (i + 1) % queue.count }
            nxt = c
        } else if i + 1 < queue.count { nxt = i + 1 }
        else if repeatMode == 1 { nxt = 0 }
        else { return }
        preparedNextToken = nil; preparingNext = false
        Task { await play(track: queue[nxt]) }
    }
    func previous() {
        if displayPosition() > 3 { seek(to: 0); return }
        guard !queue.isEmpty, let cur = current, let i = queue.firstIndex(where: { $0.id == cur.id }), i > 0 else { seek(to: 0); return }
        Task { await play(track: queue[i - 1]) }
    }
    func seek(to seconds: TimeInterval) {
        guard let file = activeFile else { basePosition = seconds; currentTime = seconds; return }
        let frame = AVAudioFramePosition(seconds * audioRate(file))
        guard frame >= 0 && frame < file.length else { return }
        loadToken += 1; let token = loadToken
        if useB { tokenB = token } else { tokenA = token }
        activePlayer.stop()
        schedule(file: file, fromFrame: frame, on: activePlayer, token: token, isActiveSink: true)
        basePosition = seconds; currentTime = seconds
        playStartedAt = isPlaying ? Date() : nil
        if isPlaying { activePlayer.play() }
        updateNowPlaying()
    }
    private func audioRate(_ file: AVAudioFile) -> Double { file.fileFormat.sampleRate }

    func handleTrackEnd() {
        if repeatMode == 2 { seek(to: 0); return }
        next(manual: false)
    }

    private func schedule(file: AVAudioFile, fromFrame: AVAudioFramePosition, on player: AVAudioPlayerNode, token: Int, isActiveSink: Bool) {
        let remaining = file.length - fromFrame
        guard remaining > 0 else { return }
        player.scheduleSegment(file, startingFrame: fromFrame, frameCount: AVAudioFrameCount(remaining), at: nil, completionCallbackType: .dataPlayedBack) { [weak self] in
            guard let self else { return }
            DispatchQueue.main.async {
                let isB = (player === self.playerB)
                let myToken = isB ? self.tokenB : self.tokenA
                guard myToken == token else { return }
                // завершение только активного неослабленного игрока обрабатываем как конец трека;
                // кроссфейд завершает трек сам через swapPreparedNext.
                if self.preparedNextToken == nil || !isB && self.useB || isB && !self.useB {
                    if (isB && self.useB) || (!isB && !self.useB) { self.handleTrackEnd() }
                }
            }
        }
    }

    // MARK: - Воспроизведение

    func play(track: Track) async {
        loadToken += 1; let token = loadToken
        preparedNextToken = nil; preparingNext = false
        await MainActor.run { current = track; errorMessage = nil; streamChoices = []; isResolving = true }
        artworkImage = await loadArtwork(track)
        // 1) локальный файл
        if let file = track.localFileName {
            let url = Self.offlineDir().appendingPathComponent(file)
            if FileManager.default.fileExists(atPath: url.path) {
                loadFile(url: url, track: track, token: token); finishResolve(); return
            }
        }
        // 2) кэш потока / резолвер -> скачивание в кэш -> бит-перфектный файл
        var candidates: [StreamResolver.Choice] = []
        if let s = track.streamURL, let u = URL(string: s) {
            candidates = [StreamResolver.Choice(title: track.title, author: track.artist, streamURL: s, videoID: track.videoID ?? "", duration: nil, score: 50)]
            _ = u
        } else {
            do { candidates = try await StreamResolver.resolveChoices(track: track, userQuery: "", maxChoices: 3) }
            catch { candidates = [] }
        }
        if let first = candidates.first {
            await MainActor.run { streamChoices = candidates }
            do {
                let local = try await downloadToCache(streamURL: first.streamURL, track: track, videoID: first.videoID)
                var t = track; t.streamURL = first.streamURL; t.videoID = first.videoID
                await MainActor.run {
                    current = t
                    if let i = queue.firstIndex(where: { $0.id == t.id }) { queue[i] = t }
                    NotificationCenter.default.post(name: .musicTrackResolved, object: t)
                }
                loadFile(url: local, track: t, token: token); finishResolve(); return
            } catch {
                await MainActor.run { errorMessage = "Не удалось скачать поток: \(error.localizedDescription)" }
            }
        }
        // 3) превью 30 сек как последний резерв
        if let p = track.previewURL, let u = URL(string: p) {
            if let local = try? await downloadToCache(streamURL: p, track: track, videoID: "preview") {
                loadFile(url: local, track: track, token: token)
                await MainActor.run { errorMessage = "Полная версия не найдена — играет превью 30 сек" }
                finishResolve(); return
            }
            _ = u
        }
        await MainActor.run { errorMessage = "Не удалось найти аудио. Проверьте интернет или зеркала в Настройках." }
        finishResolve()
    }

    func playChoice(_ choice: StreamResolver.Choice) async {
        guard var t = current else { return }
        t.streamURL = choice.streamURL; t.videoID = choice.videoID
        do {
            let local = try await downloadToCache(streamURL: choice.streamURL, track: t, videoID: choice.videoID)
            loadToken += 1
            await MainActor.run {
                current = t
                if let i = queue.firstIndex(where: { $0.id == t.id }) { queue[i] = t }
                NotificationCenter.default.post(name: .musicTrackResolved, object: t)
            }
            loadFile(url: local, track: t, token: loadToken)
        } catch {
            await MainActor.run { errorMessage = "Не удалось сыграть выбранный вариант" }
        }
    }

    private func finishResolve() { Task { @MainActor in isResolving = false } }
    private func loadArtwork(_ track: Track) async -> UIImage? {
        guard let url = track.artwork600 else { return nil }
        guard let data = try? await Net.getData(url) else { return nil }
        return UIImage(data: data)
    }

    func loadFile(url: URL, track: Track, token: Int, onInactive: Bool = false) {
        do {
            let file = try AVAudioFile(forReading: url)
            try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .default, options: [])
            try? AVAudioSession.sharedInstance().setActive(true)
            if engine.isRunning == false { try engine.start() }
            let targetUseB = onInactive ? !useB : useB
            let player = targetUseB ? playerB : playerA
            let tp = targetUseB ? tpB : tpA
            player.stop()
            tp.rate = 1; tp.pitch = 0
            if targetUseB { tokenB = token } else { tokenA = token }
            player.scheduleSegment(file, startingFrame: 0, frameCount: AVAudioFrameCount(file.length), at: nil, completionCallbackType: .dataPlayedBack) { [weak self] in
                guard let self else { return }
                DispatchQueue.main.async {
                    let myToken = targetUseB ? self.tokenB : self.tokenA
                    guard myToken == token else { return }
                    let isActive = (targetUseB == self.useB)
                    if isActive && self.preparedNextToken == nil { self.handleTrackEnd() }
                }
            }
            player.volume = soundCheckGain(for: track)
            player.play()
            if onInactive {
                inactiveFile = file
            } else {
                useB = targetUseB
                activeFile = file
                basePosition = 0; playStartedAt = Date(); playRate = 1
                let dur = Double(file.length) / file.fileFormat.sampleRate
                duration = dur > 0 ? dur : track.duration
                currentTime = 0
                isPlaying = true
                inactivePlayer.stop()
                analyzeAsync(url: url, trackID: track.id)
                updateNowPlaying()
                LiveActivityManager.shared.update(title: track.title, artist: track.artist, isPlaying: true, currentTime: 0, duration: duration)
            }
        } catch {
            Task { @MainActor in errorMessage = "Файл не читается: \(error.localizedDescription)" }
        }
    }

    func downloadToCache(streamURL: String, track: Track, videoID: String) async throws -> URL {
        guard let url = URL(string: streamURL) else { throw URLError(.badURL) }
        let ext = Self.inferExtension(streamURL: streamURL, videoID: videoID)
        let safeID = track.id.replacingOccurrences(of: ":", with: "_").replacingOccurrences(of: "/", with: "_")
        let name = "\(safeID)-\(videoID.replacingOccurrences(of: "/", with: "_")).\(ext)"
        let dest = Self.streamCacheDir().appendingPathComponent(name)
        if FileManager.default.fileExists(atPath: dest.path), (try? FileManager.default.attributesOfItem(atPath: dest.path)[.size] as? Int) ?? 0 > 10000 {
            return dest
        }
        let (tmp, _) = try await Net.session.download(from: url)
        if FileManager.default.fileExists(atPath: dest.path) { try? FileManager.default.removeItem(at: dest) }
        try FileManager.default.moveItem(at: tmp, to: dest)
        return dest
    }

    static func inferExtension(streamURL: String, videoID: String) -> String {
        let s = streamURL.lowercased()
        if videoID == "audius" { return "mp3" }
        if s.contains(".webm") || s.contains("mime=audio%2fwebm") || s.contains("audio/webm") { return "webm" }
        if s.contains(".mp3") { return "mp3" }
        if s.contains("/stream") { return "mp3" }
        if s.contains("audio%2fmp4") || s.contains("mime=audio/mp4") { return "m4a" }
        if let u = URL(string: streamURL), let ext = u.pathExtension.nilIfEmpty { return ext }
        return "m4a"
    }

    func download(_ track: Track) async throws -> Track {
        if let f = track.localFileName, FileManager.default.fileExists(atPath: Self.offlineDir().appendingPathComponent(f).path) { return track }
        let (stream, vid) = try await StreamResolver.resolve(track: track, userQuery: "")
        let cached = try await downloadToCache(streamURL: stream, track: track, videoID: vid)
        let ext = cached.pathExtension
        let name = "\(track.id.replacingOccurrences(of: ":", with: "_")).\(ext)"
        let dest = Self.offlineDir().appendingPathComponent(name)
        if !FileManager.default.fileExists(atPath: dest.path) { try FileManager.default.copyItem(at: cached, to: dest) }
        var t = track; t.streamURL = stream; t.videoID = vid; t.localFileName = name
        return t
    }

    // MARK: - Crossfade / AutoMix

    func prepareNextCrossfade() {
        guard let cur = current, let i = queue.firstIndex(where: { $0.id == cur.id }) else { return }
        let nxtIdx = (i + 1 < queue.count) ? i + 1 : (repeatMode == 1 ? 0 : -1)
        guard nxtIdx >= 0 else { return }
        let nextTrack = queue[nxtIdx]
        preparingNext = true
        let fade = max(0.5, effectiveCrossfade())
        Task {
            defer { await MainActor.run { preparingNext = false } }
            // разрешить локальный/потоковый файл следующего трека
            let url: URL?
            if let f = nextTrack.localFileName {
                let u = Self.offlineDir().appendingPathComponent(f)
                url = FileManager.default.fileExists(atPath: u.path) ? u : nil
            } else { url = nil }
            var resolvedURL = url
            if resolvedURL == nil {
                if let s = nextTrack.streamURL, let _ = URL(string: s) {
                    resolvedURL = try? await downloadToCache(streamURL: s, track: nextTrack, videoID: nextTrack.videoID ?? "")
                }
                if resolvedURL == nil, let (stream, vid) = try? await StreamResolver.resolve(track: nextTrack, userQuery: "") {
                    resolvedURL = try? await downloadToCache(streamURL: stream, track: nextTrack, videoID: vid)
                }
            }
            guard let fileURL = resolvedURL else { return }
            await MainActor.run {
                self.loadToken += 1
                self.preparedNextToken = self.loadToken
                self.loadFile(url: fileURL, track: nextTrack, token: self.loadToken, onInactive: true)
                let inactive = self.inactivePlayer
                inactive.volume = 0
                if self.automixEnabled { self.applyAutomixTempo(nextTrack: nextTrack) }
                // плавный рамп обоих игроков
                let now = AVAudioTime.hostTime(forSeconds: 0.2)
                let end = AVAudioTime.hostTime(forSeconds: max(0.3, fade))
                self.activePlayer.setVolume(0.0001, atTime: end)
                inactive.setVolume(self.soundCheckGain(for: nextTrack), atTime: end)
                _ = now
                DispatchQueue.main.asyncAfter(deadline: .now() + fade) { [weak self] in
                    guard let self, self.preparedNextToken != nil else { return }
                    self.swapToPrepared(nextTrack: nextTrack)
                }
            }
        }
    }

    private func applyAutomixTempo(nextTrack: Track) {
        guard let cur = current, let a = bpmCache[cur.id], let b = bpmCache[nextTrack.id], a > 0, b > 0 else { return }
        let rate = Float(min(1.08, max(0.92, a / b)))
        inactiveTP.rate = rate
        bpmEnabledNote = "AutoMix: темп \(Int(b)) → \(Int(a)) BPM, rate \(String(format: "%.2f", rate))"
    }

    private func swapToPrepared(nextTrack: Track) {
        let old = activePlayer
        useB.toggle()
        activeFile = inactiveFile
        inactiveFile = nil
        preparedNextToken = nil
        current = nextTrack
        if let i = queue.firstIndex(where: { $0.id == nextTrack.id }) { queueSourceName = queueSourceName }
        basePosition = 0; currentTime = 0
        playRate = inactiveTP.rate
        duration = activeFile.map { Double($0.length) / $0.fileFormat.sampleRate } ?? nextTrack.duration
        playStartedAt = Date()
        old.stop(); old.volume = soundCheckGain(for: nextTrack)
        activeTP.rate = playRate
        isPlaying = true
        updateNowPlaying()
        LiveActivityManager.shared.update(title: nextTrack.title, artist: nextTrack.artist, isPlaying: true, currentTime: 0, duration: duration)
    }
}

extension String { var nilIfEmpty: String? { isEmpty ? nil : self } }
extension Notification.Name { static let musicTrackResolved = Notification.Name("musicapp.trackResolved") }

