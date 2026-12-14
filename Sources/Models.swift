import Foundation

struct Track: Identifiable, Codable, Hashable {
    var id: String               // stable key: iTunes trackId or "yt:<videoId>"
    var title: String
    var artist: String
    var album: String? = nil
    var duration: TimeInterval
    var artworkURL: String? = nil
    var explicit: Bool = false
    var previewURL: String? = nil
    var videoID: String? = nil
    var streamURL: String? = nil
    var localFileName: String? = nil
    var addedAt: Date = Date()
    var collectionID: Int? = nil
    var genre: String? = nil

    var isDownloaded: Bool { localFileName != nil }
    var artwork600: URL? {
        guard let s = artworkURL else { return nil }
        return URL(string: s.replacingOccurrences(of: "100x100bb.jpg", with: "600x600bb.jpg"))
    }
    func refDuration() -> Int { Int(duration.rounded()) }
}

struct Playlist: Identifiable, Codable {
    var id: UUID = UUID()
    var name: String
    var trackIDs: [String] = []
    var createdAt: Date = Date()
    var folder: String? = nil       // папка плейлистов (Медиатека)
    var isFolder: Bool = false      // если true — это сама папка, trackIDs не используются
}

struct LyricWord: Identifiable, Codable, Hashable {
    var time: TimeInterval
    var text: String
    var id: Int { Int(time * 1000) }
}

struct LyricLine: Identifiable, Codable, Hashable {
    var id: Int { time1000 }
    var time: TimeInterval
    var text: String
    var words: [LyricWord]? = nil   // пословная синхронизация (Enhanced LRC)
    var time1000: Int { Int(time * 1000) }
}

struct AlbumSummary: Identifiable, Hashable {
    var id: Int { collectionID }
    var collectionID: Int
    var title: String
    var artist: String
    var artworkURL: String? = nil
    var trackCount: Int? = nil
}

struct ArtistSummary: Identifiable, Hashable {
    var id: String { name }
    var name: String
    var artworkURL: String? = nil
}

extension Track {
    static func imported(fileName: String, title: String, artist: String, duration: TimeInterval) -> Track {
        var t = Track(id: "file:\(fileName)", title: title, artist: artist,
                      duration: duration, localFileName: fileName)
        t.addedAt = Date()
        return t
    }
}
