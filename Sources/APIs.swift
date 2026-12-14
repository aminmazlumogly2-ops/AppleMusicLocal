import Foundation

enum Net {
    static var session: URLSession = {
        let c = URLSessionConfiguration.default
        c.timeoutIntervalForRequest = 15
        c.timeoutIntervalForResource = 60
        c.requestCachePolicy = .returnCacheDataElseLoad
        c.httpAdditionalHeaders = ["User-Agent": "Mozilla/5.0 (iPhone; CPU iPhone OS 18_0 like Mac OS X) AppleWebKit/605.1.15 Музыка/1.0"]
        return URLSession(configuration: c)
    }()
    static func get<T: Decodable>(_ url: URL) async throws -> T {
        var r = URLRequest(url: url)
        r.setValue("application/json", forHTTPHeaderField: "Accept")
        let (data, resp) = try await session.data(for: r)
        guard let http = resp as? HTTPURLResponse, (200..<300).contains(http.statusCode) else { throw URLError(.badServerResponse) }
        return try JSONDecoder().decode(T.self, from: data)
    }
    static func getData(_ url: URL) async throws -> Data {
        let (data, resp) = try await session.data(from: url)
        guard let http = resp as? HTTPURLResponse, (200..<300).contains(http.statusCode) else { throw URLError(.badServerResponse) }
        return data
    }
    static var storefront: String {
        let v = UserDefaults.standard.string(forKey: "musicapp.storefront") ?? "ru"
        return ["ru","us","jp","kr","tw","hk"].contains(v) ? v : "ru"
    }
}

private struct ITunesResponse: Decodable { let results: [ITunesItem] }
private struct ITunesItem: Decodable {
    let trackId: Int?; let collectionId: Int?; let artistId: Int?
    let trackName: String?; let artistName: String?; let collectionName: String?
    let trackTimeMillis: Int?; let artworkUrl100: String?; let previewUrl: String?
    let trackExplicitness: String?; let collectionExplicitness: String?
    let primaryGenreName: String?; let trackCount: Int?
}

extension ITunesItem {
    var asTrack: Track? {
        guard let id = trackId, let title = trackName, let artist = artistName else { return nil }
        return Track(id: "it:\(id)", title: title, artist: artist, album: collectionName,
                     duration: TimeInterval(trackTimeMillis ?? 0) / 1000.0,
                     artworkURL: artworkUrl100,
                     explicit: trackExplicitness == "explicit" || collectionExplicitness == "explicit",
                     previewURL: previewUrl, collectionID: collectionId, genre: primaryGenreName)
    }
}

enum Catalog {
    static func searchSongs(query: String, limit: Int = 40) async throws -> [Track] {
        var c = URLComponents(string: "https://itunes.apple.com/search")!
        c.queryItems = [URLQueryItem(name: "term", value: query), URLQueryItem(name: "media", value: "music"),
                        URLQueryItem(name: "entity", value: "song"), URLQueryItem(name: "country", value: Net.storefront),
                        URLQueryItem(name: "limit", value: "\(limit)")]
        let r: ITunesResponse = try await Net.get(c.url!)
        return r.results.compactMap { $0.asTrack }
    }
    static func searchAlbums(query: String, limit: Int = 30) async throws -> [AlbumSummary] {
        var c = URLComponents(string: "https://itunes.apple.com/search")!
        c.queryItems = [URLQueryItem(name: "term", value: query), URLQueryItem(name: "media", value: "music"),
                        URLQueryItem(name: "entity", value: "album"), URLQueryItem(name: "country", value: Net.storefront),
                        URLQueryItem(name: "limit", value: "\(limit)")]
        let r: ITunesResponse = try await Net.get(c.url!)
        return r.results.compactMap { item in
            guard let cid = item.collectionId, let title = item.collectionName, let artist = item.artistName else { return nil }
            return AlbumSummary(collectionID: cid, title: title, artist: artist, artworkURL: item.artworkUrl100, trackCount: item.trackCount)
        }
    }
    static func searchArtists(query: String, limit: Int = 30) async throws -> [ArtistSummary] {
        var c = URLComponents(string: "https://itunes.apple.com/search")!
        c.queryItems = [URLQueryItem(name: "term", value: query), URLQueryItem(name: "media", value: "music"),
                        URLQueryItem(name: "entity", value: "musicArtist"), URLQueryItem(name: "country", value: Net.storefront),
                        URLQueryItem(name: "limit", value: "\(limit)")]
        let r: ITunesResponse = try await Net.get(c.url!)
        return r.results.compactMap { item in
            guard let artist = item.artistName else { return nil }
            return ArtistSummary(name: artist, artworkURL: item.artworkUrl100)
        }
    }
    static func lookupAlbum(collectionID: Int) async throws -> [Track] {
        var c = URLComponents(string: "https://itunes.apple.com/lookup")!
        c.queryItems = [URLQueryItem(name: "id", value: "\(collectionID)"), URLQueryItem(name: "entity", value: "song"), URLQueryItem(name: "country", value: Net.storefront)]
        let r: ITunesResponse = try await Net.get(c.url!)
        return r.results.compactMap { $0.asTrack }
    }
    /// Пакетный Lookup до 200 ID за запрос.
    static func trackDetails(ids: String) async throws -> [Track] {
        var c = URLComponents(string: "https://itunes.apple.com/lookup")!
        c.queryItems = [URLQueryItem(name: "id", value: ids), URLQueryItem(name: "entity", value: "song"), URLQueryItem(name: "country", value: Net.storefront)]
        let r: ITunesResponse = try await Net.get(c.url!)
        return r.results.compactMap { $0.asTrack }
    }
    static func chartSongs(limit: Int = 30) async throws -> [Track] {
        let url = URL(string: "https://rss.itunes.apple.com/api/v1/\(Net.storefront)/apple-music/top-songs/\(limit)/explicit.json")!
        struct Feed: Decodable { let results: [Entry] }
        struct Entry: Decodable { let id: String; let name: String; let artistName: String; let artworkUrl100: String; let url: String; let kind: String? }
        let r: Feed = try await Net.get(url)
        let ids = r.results.map(\.id).joined(separator: ",")
        var details: [String: Track] = [:]
        if let matched = try? await trackDetails(ids: ids) { for t in matched { details[t.id] = t } }
        return r.results.map { e in
            let key = "it:\(e.id)"
            if let d = details[key] { return d }
            return Track(id: key, title: e.name, artist: e.artistName, duration: 0, artworkURL: e.artworkUrl100, explicit: true)
        }
    }
}

// MARK: - Deezer Public API (витрина метаданных, без ключа)
enum DeezerAPI {
    private struct Resp: Decodable { let data: [Item]? }
    private struct Item: Decodable {
        let id: Int?; let title: String?; let duration: Int?
        let explicit_lyrics: Int?; let preview: String?
        let artist: Artist?; let album: Album?
    }
    private struct Artist: Decodable { let name: String? }
    private struct Album: Decodable { let title: String?; let cover_medium: String? }
    static func searchSongs(query: String, limit: Int = 30) async -> [Track] {
        var c = URLComponents(string: "https://api.deezer.com/search")!
        c.queryItems = [URLQueryItem(name: "q", value: query), URLQueryItem(name: "limit", value: "\(limit)")]
        guard let url = c.url else { return [] }
        let r: Resp
        do { r = try await Net.get(url) } catch { return [] }
        return (r.data ?? []).compactMap { item in
            guard let id = item.id, let title = item.title, let artist = item.artist?.name else { return nil }
            return Track(id: "dz:\(id)", title: title, artist: artist, album: item.album?.title,
                         duration: TimeInterval(item.duration ?? 0), artworkURL: item.album?.cover_medium,
                         explicit: item.explicit_lyrics == 1, previewURL: item.preview)
        }
    }
}

// MARK: - LRCLIB lyrics (synced + Enhanced LRC со словами)
private struct LRCLIBResponse: Decodable { let syncedLyrics: String?; let plainLyrics: String?; let trackName: String?; let artistName: String?; let duration: Double? }

enum LyricsAPI {
    static func fetch(title: String, artist: String, duration: TimeInterval) async -> (synced: [LyricLine], plain: String?)? {
        // 1) точный /api/get по длительности
        var c = URLComponents(string: "https://lrclib.net/api/get")!
        c.queryItems = [URLQueryItem(name: "track_name", value: title), URLQueryItem(name: "artist_name", value: artist), URLQueryItem(name: "duration", value: "\(Int(duration))")]
        if let url = c.url, let r = await fetchOne(url) { return decode(r) }
        // 2) поиск /api/search — ближайшее совпадение по длительности
        var s = URLComponents(string: "https://lrclib.net/api/search")!
        s.queryItems = [URLQueryItem(name: "track_name", value: title), URLQueryItem(name: "artist_name", value: artist)]
        if let url = s.url, let (data, _) = try? await Net.session.data(for: req(url)),
           let arr = try? JSONDecoder().decode([LRCLIBResponse].self, from: data), !arr.isEmpty {
            let best = arr.min(by: { abs(($0.duration ?? 0) - duration) < abs(($1.duration ?? 0) - duration) }) ?? arr[0]
            return decode(best)
        }
        return nil
    }
    private static func req(_ url: URL) -> URLRequest { var r = URLRequest(url: url); r.setValue("MyzykaPlayer/1.0 (local iOS player; lrclib client)", forHTTPHeaderField: "User-Agent"); return r }
    private static func fetchOne(_ url: URL) async -> LRCLIBResponse? {
        guard let (data, resp) = try? await Net.session.data(for: req(url)),
              let http = resp as? HTTPURLResponse, http.statusCode == 200 else { return nil }
        return try? JSONDecoder().decode(LRCLIBResponse.self, from: data)
    }
    private static func decode(_ r: LRCLIBResponse) -> (synced: [LyricLine], plain: String?) {
        var synced: [LyricLine] = []
        if let s = r.syncedLyrics, !s.isEmpty { synced = parseEnhancedLRC(s) }
        return (synced, r.plainLyrics)
    }
    /// Enhanced LRC: "[mm:ss.xx] <mm:ss.xx>word <mm:ss.xx>word" — извлекаем слова.
    static func parseEnhancedLRC(_ text: String) -> [LyricLine] {
        var out: [LyricLine] = []
        for raw in text.split(separator: "\n") {
            let line = String(raw)
            guard line.hasPrefix("["), let close = line.firstIndex(of: "]") else { continue }
            let stamp = String(line[line.index(after: line.startIndex)..<close])
            guard let t = lrcTime(stamp) else { continue }
            let rest = String(line[line.index(after: close)...])
            var words: [LyricWord] = []
            var clean = ""
            var i = rest.startIndex
            while i < rest.endIndex {
                if rest[i] == "<", let c = rest[i...].firstIndex(of: ">") {
                    let tag = String(rest[rest.index(after: i)..<c])
                    let wt = lrcTime(tag)
                    // следующее слово
                    var j = rest.index(after: c)
                    var w = ""
                    while j < rest.endIndex && rest[j] != "<" { w.append(rest[j]); j = rest.index(after: j) }
                    let word = w.trimmingCharacters(in: .whitespaces)
                    if !word.isEmpty {
                        if let wt { words.append(LyricWord(time: wt, text: word)) }
                        clean += (clean.isEmpty ? "" : " ") + word
                    }
                    i = j
                } else { clean.append(rest[i]); i = rest.index(after: i) }
            }
            out.append(LyricLine(time: t, text: clean.trimmingCharacters(in: .whitespaces), words: words.isEmpty ? nil : words))
        }
        return out.sorted { $0.time < $1.time }
    }
    private static func lrcTime(_ stamp: String) -> TimeInterval? {
        let parts = stamp.split(separator: ":")
        guard parts.count == 2, let mm = Double(parts[0]), var ss = Double(parts[1]) else { return nil }
        if ss >= 60 { ss = ss.truncatingRemainder(dividingBy: 60) }
        return mm * 60 + ss
    }
}

// MARK: - MusicBrainz (1 req/s, осмысленный User-Agent, кэш событий)
private actor MBThrottle {
    static let shared = MBThrottle()
    private var last = Date.distantPast
    func wait() async {
        let now = Date(); let gap = now.timeIntervalSince(last)
        if gap < 1.05 { try? await Task.sleep(nanoseconds: UInt64((1.05 - gap) * 1_000_000_000)) }
        last = Date()
    }
}
struct MBEventsResponse: Decodable { let events: [MBEvent]? }
struct MBEvent: Decodable, Identifiable, Codable, Hashable {
    let id: String?; let type: String?; let name: String?; let date: String?; let setlist: String?
    let area: MBArea?; let artistCredit: [MBArtistCredit]?
}
struct MBArea: Decodable, Codable, Hashable { let name: String? }
struct MBArtistCredit: Decodable, Codable, Hashable { let artist: MBArtist? }
struct MBArtist: Decodable, Codable, Hashable { let id: String?; let name: String? }

enum ConcertsAPI {
    private static func mbRequest(_ url: URL) async -> Data? {
        await MBThrottle.shared.wait()
        var req = URLRequest(url: url)
        req.setValue("MyzykaPlayer/1.0 ( iOS local player; concert lookup )", forHTTPHeaderField: "User-Agent")
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        return try? await Net.session.data(for: req).0
    }
    static func events(forArtistMBID mbid: String) async -> [MBEvent] {
        var c = URLComponents(string: "https://musicbrainz.org/ws/2/event/")!
        c.queryItems = [URLQueryItem(name: "query", value: "arid:\(mbid) AND type:Concert"), URLQueryItem(name: "fmt", value: "json"), URLQueryItem(name: "limit", value: "20")]
        guard let url = c.url, let data = await mbRequest(url),
              let r = try? JSONDecoder().decode(MBEventsResponse.self, from: data) else { return [] }
        return (r.events ?? [])
    }
    static func artistMBID(name: String) async -> String? {
        var c = URLComponents(string: "https://musicbrainz.org/ws/2/artist/")!
        c.queryItems = [URLQueryItem(name: "query", value: "artist:\(name)"), URLQueryItem(name: "fmt", value: "json"), URLQueryItem(name: "limit", value: "1")]
        guard let url = c.url, let data = await mbRequest(url) else { return nil }
        struct R: Decodable { let artists: [MBArtist]? }
        guard let r = try? JSONDecoder().decode(R.self, from: data) else { return nil }
        return r.artists?.first?.id
    }
    static func events(forArtistName name: String) async -> [MBEvent] {
        guard let mbid = await artistMBID(name: name) else { return [] }
        return await events(forArtistMBID: mbid)
    }
}
