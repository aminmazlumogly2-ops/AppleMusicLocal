import Foundation

/// Каскадный резолвер звука (без цензуры и блюра):
/// (а) локально — обрабатывает AudioEngine до вызова сюда;
/// (б) открытые каталоги: Audius (320 кбит/с) + Jamendo (если задан client_id в Настройках);
/// (в) зеркала Invidious/Piped из Настроек (меняются без пересборки);
/// (г) резервный клиентский InnerTube (youtubei).
/// В каждом зеркале: строгий проход ±3 c к эталону, затем мягкий ±15 c.
/// Бanned-слова режутся всегда, кроме случая когда пользователь сам их искал.
enum StreamResolver {
    static var instances: [String] {
        let stored = (UserDefaults.standard.stringArray(forKey: "musicapp.instances") ?? [])
            .map { $0.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: "/", with: "") }.filter { !$0.isEmpty }
        return stored.isEmpty ? ["yt.chocolatemoo53.com", "inv.nadeko.net", "invidious.nerdvpn.de"] : stored
    }
    static var pipedInstances: [String] {
        let stored = (UserDefaults.standard.stringArray(forKey: "musicapp.piped") ?? [])
            .map { $0.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: "/", with: "") }.filter { !$0.isEmpty }
        return stored.isEmpty ? ["piped.video", "piped.adminforge.de", "pipedapi.kavin.rocks"] : stored
    }
    static let bannedWords = ["slowed", "reverb", "nightcore", "karaoke", "instrumental", "cover", "live", "radio edit", "clean version", "censored", "clean", "explicit clean", "8d audio", "bass boosted"]

    struct Choice: Identifiable {
        var id: String { streamURL }
        var title: String
        var author: String
        var streamURL: String
        var videoID: String
        var duration: Int?
        var score: Int
    }

    static func resolve(track: Track, userQuery: String) async throws -> (String, String) {
        let choices = try await resolveChoices(track: track, userQuery: userQuery, maxChoices: 1)
        guard let first = choices.first else { throw URLError(.unknown) }
        return (first.streamURL, first.videoID)
    }

    static func resolveChoices(track: Track, userQuery: String, maxChoices: Int = 3) async throws -> [Choice] {
        let query = "\(track.artist) \(track.title)"
        let userWantsBanned = bannedWords.contains { userQuery.lowercased().contains($0) }
        let ref = track.refDuration()

        // (б) Audius — мгновенный прямой MP3-поток до 320 кбит/с
        if let url = try? await audiusStream(track: track, ref: ref, userWantsBanned: userWantsBanned) {
            return [Choice(title: track.title, author: track.artist, streamURL: url, videoID: "audius", duration: ref > 0 ? ref : nil, score: 100)]
        }
        // (б) Jamendo v3.0 (нужен client_id из Настроек)
        if let url = try? await jamendoStream(track: track, ref: ref, userWantsBanned: userWantsBanned) {
            return [Choice(title: track.title, author: track.artist, streamURL: url, videoID: "jamendo", duration: ref > 0 ? ref : nil, score: 95)]
        }

        // (в) зеркала: строгий ±3 c
        var strict = await mirrorChoices(query: query, track: track, ref: ref, userWantsBanned: userWantsBanned, tolerance: 3, limit: maxChoices)
        if !strict.isEmpty { return strict }
        // (г) InnerTube
        if let c = try? await InnerTube.bestChoice(track: track, ref: ref, userWantsBanned: userWantsBanned) {
            return [c]
        }
        // мягкий второй проход ±15 c по зеркалам
        strict = await mirrorChoices(query: query, track: track, ref: ref, userWantsBanned: userWantsBanned, tolerance: 15, limit: maxChoices)
        if !strict.isEmpty { return strict }
        throw URLError(.unknown)
    }

    private struct Cand { var title: String; var author: String; var videoID: String; var length: Int?; var host: String; var piped: Bool }

    private static func mirrorChoices(query: String, track: Track, ref: Int, userWantsBanned: Bool, tolerance: Int, limit: Int) async -> [Choice] {
        var scored: [(cand: Cand, score: Int)] = []
        for host in instances {
            if let items = try? await invSearch(host: host, query: query) {
                for it in items { scored.append((prefixCand(it, host: host), score(it.title, it.author, it.lengthSeconds, ref: ref, userWantsBanned: userWantsBanned, tolerance: tolerance))) }
            }
        }
        for host in pipedInstances {
            if let items = try? await pipedSearch(host: host, query: query) {
                for it in items { scored.append((it.cand(host: host), score(it.title, it.uploaderName, it.duration, ref: ref, userWantsBanned: userWantsBanned, tolerance: tolerance))) }
            }
        }
        scored = scored.filter { $0.score > -999 }.sorted { $0.score > $1.score }
        var out: [Choice] = []; var seen = Set<String>()
        for s in scored.prefix(8) {
            guard seen.insert(s.cand.videoID).inserted else { continue }
            if let url = try? await audioURL(for: s.cand) {
                out.append(Choice(title: s.cand.title, author: s.cand.author, streamURL: url, videoID: s.cand.videoID, duration: s.cand.length, score: s.score))
            }
            if out.count >= limit { break }
        }
        return out
    }

    /// Скоринг анти-блюр/анти-мусор. -1000 = отклонить.
    static func score(_ titleRaw: String?, _ authorRaw: String?, _ length: Int?, ref: Int, userWantsBanned: Bool, tolerance: Int) -> Int {
        let t = (titleRaw ?? "").lowercased()
        let a = (authorRaw ?? "").lowercased()
        if !userWantsBanned, bannedWords.contains(where: { t.contains($0) }) { return -1000 }
        let known = ref > 30
        if known, let len = length, len > 0, abs(len - ref) > tolerance { return -1000 }
        var s = 0
        if known, let len = length { let d = abs(len - ref); s += (d <= 3 ? 60 : d <= 15 ? 25 : 0) }
        else { s += 20 }
        if titleRaw != nil { s += 10 }
        let bonusWords = ["official audio", "official video", "topic", "vevo", "official music", "audio"] 
        for w in bonusWords where t.contains(w) || a.contains(w) { s += 8 }
        if t.contains("explicit") || a.contains("topic") { s += 5 }
        return s
    }

    // MARK: Audius
    private struct AudiusTrack: Decodable { let id: String?; let title: String?; let duration: Int?; let user: AudiusUser? }
    private struct AudiusUser: Decodable { let name: String? }
    private struct AudiusResponse: Decodable { let data: [AudiusTrack]? }
    static func audiusStream(track: Track, ref: Int, userWantsBanned: Bool) async throws -> String {
        var c = URLComponents(string: "https://discoveryprovider.audius.co/v1/tracks/search")!
        c.queryItems = [URLQueryItem(name: "query", value: "\(track.artist) \(track.title)"), URLQueryItem(name: "limit", value: "10"), URLQueryItem(name: "app_name", value: "MuzykaPlayer")]
        let r: AudiusResponse = try await Net.get(c.url!)
        let wantTitle = track.title.lowercased(); let wantArtist = track.artist.lowercased()
        var best: (id: String, diff: Int)?
        for t in r.data ?? [] {
            guard let id = t.id, let title = t.title?.lowercased() else { continue }
            let userName = (t.user?.name ?? "").lowercased()
            guard title.contains(wantTitle) || wantTitle.contains(title) || userName.contains(wantArtist) else { continue }
            if !userWantsBanned, bannedWords.contains(where: { title.contains($0) }) { continue }
            let diff = (t.duration != nil && ref > 30) ? abs(t.duration! - ref) : 999
            if ref > 30, diff > 15 { continue }
            if best == nil || diff < best!.diff { best = (id, diff) }
        }
        guard let id = best?.id else { throw URLError(.badServerResponse) }
        return "https://discoveryprovider.audius.co/v1/tracks/\(id)/stream?app_name=MuzykaPlayer"
    }

    // MARK: Jamendo v3.0
    private struct JamendoResp: Decodable { let results: [JamendoTrack]? }
    private struct JamendoTrack: Decodable { let id: Int?; let name: String?; let duration: Int?; let audio: String?; let artist_name: String? }
    static func jamendoStream(track: Track, ref: Int, userWantsBanned: Bool) async throws -> String {
        let clientID = UserDefaults.standard.string(forKey: "musicapp.jamendo") ?? ""
        guard !clientID.isEmpty else { throw URLError(.badServerResponse) }
        var c = URLComponents(string: "https://api.jamendo.com/v3.0/tracks/")!
        c.queryItems = [URLQueryItem(name: "client_id", value: clientID), URLQueryItem(name: "format", value: "json"),
                        URLQueryItem(name: "search", value: "\(track.artist) \(track.title)"), URLQueryItem(name: "limit", value: "10"), URLQueryItem(name: "audioformat", value: "mp32")]
        let r: JamendoResp = try await Net.get(c.url!)
        for t in r.results ?? [] {
            guard let audio = t.audio else { continue }
            let name = (t.name ?? "").lowercased()
            if !userWantsBanned, bannedWords.contains(where: { name.contains($0) }) { continue }
            if ref > 30, let d = t.duration, abs(d - ref) > 15 { continue }
            return audio
        }
        throw URLError(.badServerResponse)
    }

    // MARK: Invidious
    private struct InvSearchItem: Decodable { let title: String?; let videoId: String?; let author: String?; let lengthSeconds: Int? }
    private struct InvVideo: Decodable { let lengthSeconds: Int?; let adaptiveFormats: [InvFormat]? }
    private struct InvFormat: Decodable { let itag: String?; let type: String?; let url: String?; let bitrate: Int? }
    private static func prefixCand(_ it: InvSearchItem, host: String) -> Cand {
        Cand(title: it.title ?? "", author: it.author ?? "", videoID: it.videoId ?? "", length: it.lengthSeconds, host: host, piped: false)
    }
    private static func invSearch(host: String, query: String) async throws -> [InvSearchItem] {
        var c = URLComponents(string: "https://\(host)/api/v1/search")!
        c.queryItems = [URLQueryItem(name: "q", value: query), URLQueryItem(name: "type", value: "video")]
        return try await Net.get(c.url!)
    }
    private static func invAudio(host: String, videoID: String) async throws -> String {
        let url = URL(string: "https://\(host)/api/v1/videos/\(videoID)")!
        let v: InvVideo = try await Net.get(url)
        guard let formats = v.adaptiveFormats else { throw URLError(.badServerResponse) }
        let audios = formats.filter { ($0.type ?? "").hasPrefix("audio") && $0.url?.isEmpty == false }
        if let f = audios.first(where: { $0.itag == "140" })?.url { return f }
        // максимальный битрейт среди audio/mp4, затем любой audio
        if let f = audios.filter { ($0.type ?? "").contains("audio/mp4") }.max(by: { ($0.bitrate ?? 0) < ($1.bitrate ?? 0) })?.url { return f }
        if let f = audios.max(by: { ($0.bitrate ?? 0) < ($1.bitrate ?? 0) })?.url { return f }
        throw URLError(.badServerResponse)
    }

    // MARK: Piped
    private struct PipedSearchResp: Decodable { let items: [PipedItem]?; let content: [PipedItem]? }
    private struct PipedItem: Decodable {
        let title: String?; let url: String?; let uploaderName: String?; let duration: Int?
        var videoID: String? { url?.components(separatedBy: "/watch?v=").last }
        func cand(host: String) -> Cand { Cand(title: title ?? "", author: uploaderName ?? "", videoID: videoID ?? "", length: duration, host: host, piped: true) }
    }
    private struct PipedStreams: Decodable { let audioStreams: [PipedAudio]? }
    private struct PipedAudio: Decodable { let url: String?; let bitrate: Int?; let mimeType: String? }
    private static func pipedSearch(host: String, query: String) async throws -> [PipedItem] {
        var c = URLComponents(string: "https://\(host)/search")!
        c.queryItems = [URLQueryItem(name: "q", value: query), URLQueryItem(name: "filter", value: "music_songs")]
        let r: PipedSearchResp = try await Net.get(c.url!)
        return r.content ?? r.items ?? []
    }
    private static func pipedAudio(host: String, videoID: String) async throws -> String {
        let url = URL(string: "https://\(host)/streams/\(videoID)")!
        let v: PipedStreams = try await Net.get(url)
        guard let streams = v.audioStreams, !streams.isEmpty else { throw URLError(.badServerResponse) }
        if let u = streams.max(by: { ($0.bitrate ?? 0) < ($1.bitrate ?? 0) })?.url { return u }
        throw URLError(.badServerResponse)
    }

    private static func audioURL(for cand: Cand) async throws -> String {
        cand.piped ? try await pipedAudio(host: cand.host, videoID: cand.videoID) : try await invAudio(host: cand.host, videoID: cand.videoID)
    }
}

// MARK: - InnerTube (youtubei) резервный клиент
enum InnerTube {
    private struct SearchResp: Decodable { let contents: Contents? }
    private struct Contents: Decodable { let twoColumnSearchResultsRenderer: SearchRenderer? }
    private struct SearchRenderer: Decodable { let primaryContents: PrimaryContents? }
    private struct PrimaryContents: Decodable { let sectionListRenderer: SectionList? }
    private struct SectionList: Decodable { let contents: [SectionContent]? }
    private struct SectionContent: Decodable { let itemSectionRenderer: ItemSection?; let musicShelfRenderer: MusicShelf? }
    private struct ItemSection: Decodable { let contents: [VideoItem]? }
    private struct MusicShelf: Decodable { let contents: [ShelfItem]? }
    private struct ShelfItem: Decodable { let musicTwoRowItemRenderer: TwoRow?; let musicResponsiveListItemRenderer: ListItem? }
    private struct TwoRow: Decodable { let navigationEndpoint: NavEndpoint? }
    private struct ListItem: Decodable { let navigationEndpoint: NavEndpoint? }
    private struct NavEndpoint: Decodable { let watchEndpoint: WatchEndpoint? }
    private struct WatchEndpoint: Decodable { let videoId: String? }
    private struct VideoItem: Decodable { let videoRenderer: VideoRenderer? }
    private struct VideoRenderer: Decodable { let videoId: String?; let lengthText: LengthText?; let title: TitleRuns? }
    private struct LengthText: Decodable { let simpleText: String? }
    private struct TitleRuns: Decodable { let runs: [Run]? }
    private struct Run: Decodable { let text: String? }

    private struct PlayerResp: Decodable { let streamingData: StreamingData? }
    private struct StreamingData: Decodable { let adaptiveFormats: [Fmt]?; let formats: [Fmt]? }
    private struct Fmt: Decodable { let mimeType: String?; let bitrate: Int?; let url: String?; let cipher: String?; let signatureCipher: String? }

    static func bestChoice(track: Track, ref: Int, userWantsBanned: Bool) async throws -> StreamResolver.Choice {
        let videoID = try await searchVideoID(artist: track.artist, title: track.title)
        let url = try await audioStreamURL(videoID: videoID)
        return StreamResolver.Choice(title: track.title, author: track.artist, streamURL: url, videoID: videoID, duration: ref > 0 ? ref : nil, score: 40)
    }

    private static func post(_ path: String, _ body: [String: Any]) async throws -> Data {
        guard let url = URL(string: "https://www.youtube.com/\(path)") else { throw URLError(.badURL) }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("Mozilla/5.0 (iPhone; CPU iPhone OS 18_0 like Mac OS X) AppleWebKit/605.1.15", forHTTPHeaderField: "User-Agent")
        req.httpBody = try JSONSerialization.data(withJSONObject: body)
        let (data, resp) = try await Net.session.data(for: req)
        guard let http = resp as? HTTPURLResponse, (200..<300).contains(http.statusCode) else { throw URLError(.badServerResponse) }
        return data
    }
    private static var context: [String: Any] {
        ["context": ["client": ["clientName": "ANDROID", "clientVersion": "19.09.37", "deviceModel": "Pixel 8", "osName": "Android", "osVersion": "14", "hl": "en"]]]
    }
    private static func searchVideoID(artist: String, title: String) async throws -> String {
        var body = context
        body["query"] = "\(artist) \(title)"
        body["params"] = "EgWkaGF0Y2hlZCBxdWVyeQ%3D%3D"
        let data = try await post("youtubei/v1/search?key=AIzaSyA8eiZmM1FaDVjRy-df2KTyQ_vz_yYM39w", body)
        let r = try JSONDecoder().decode(SearchResp.self, from: data)
        let sections = r.contents?.twoColumnSearchResultsRenderer?.primaryContents?.sectionListRenderer?.contents ?? []
        for sec in sections {
            if let items = sec.itemSectionRenderer?.contents {
                for it in items { if let vid = it.videoRenderer?.videoId { return vid } }
            }
            if let items = sec.musicShelfRenderer?.contents {
                for it in items {
                    if let vid = it.musicResponsiveListItemRenderer?.navigationEndpoint?.watchEndpoint?.videoId { return vid }
                    if let vid = it.musicTwoRowItemRenderer?.navigationEndpoint?.watchEndpoint?.videoId { return vid }
                }
            }
        }
        throw URLError(.badServerResponse)
    }
    private static func audioStreamURL(videoID: String) async throws -> String {
        var body = context
        body["videoId"] = videoID
        body["playbackContext"] = ["contentPlaybackContext": ["vis": 0, "splay": false, "lac": 0, "lact": 0]]
        body["racyKillswitch"] = ["contextualMusic": false]
        let data = try await post("youtubei/v1/player?key=AIzaSyA8eiZmM1FaDVjRy-df2KTyQ_vz_yYM39w", body)
        let r = try JSONDecoder().decode(PlayerResp.self, from: data)
        let formats = (r.streamingData?.adaptiveFormats ?? []) + (r.streamingData?.formats ?? [])
        let audios = formats.filter { ($0.mimeType ?? "").hasPrefix("audio") && $0.url?.isEmpty == false }
        // Прямые URL без расшифровки (ANDROID-клиент обычно отдаёт url напрямую).
        // Форматы только с cipher/signatureCipher требуют JS-расшифровки и здесь пропускаются.
        if let u = audios.max(by: { ($0.bitrate ?? 0) < ($1.bitrate ?? 0) })?.url { return u }
        throw URLError(.badServerResponse)
    }
}
