import Foundation
import UniformTypeIdentifiers

/// Резервная копия медиатеки: .musicbackup — ZIP (stored, без сжатия) с
/// manifest.json (БД: треки/плейлисты/папки/лайки/баны/пины/Replay/тексты)
/// и самими аудиофайлами из Documents/OfflineMusic.
enum BackupManager {
    static let manifestName = "manifest.json"

    static func makeBackupURL(library: LibraryStore) throws -> URL {
        let entries = try collectEntries(library: library)
        let data = ZipWriter.archive(entries: entries)
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("MuzykaBackup", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent("Muzyka.musicbackup")
        try data.write(to: url, options: [.atomic])
        return url
    }

    private static func collectEntries(library: LibraryStore) throws -> [(name: String, data: Data)] {
        var entries: [(String, Data)] = []
        let payload = BackupPayload(snapshot: library.snapshot())
        let manifest = try JSONEncoder().encode(payload)
        entries.append((manifestName, manifest))
        // аудиофайлы скачанных треков
        var seen = Set<String>()
        for t in library.tracks {
            guard let f = t.localFileName, seen.insert(f).inserted else { continue }
            let url = AudioEngine.offlineDir().appendingPathComponent(f)
            if let data = try? Data(contentsOf: url) {
                entries.append((f, data))
            }
        }
        return entries
    }

    static func restore(from url: URL, library: LibraryStore) throws {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let data = try Data(contentsOf: url)
        let entries = try ZipReader.entries(from: data)
        guard let manifestEntry = entries.first(where: { $0.name == manifestName }),
              let payload = try? JSONDecoder().decode(BackupPayload.self, from: manifestEntry.data) else {
            throw BackupError.badArchive
        }
        // сначала файлы, потом БД
        for e in entries where e.name != manifestName {
            let dest = AudioEngine.offlineDir().appendingPathComponent(e.name)
            if !FileManager.default.fileExists(atPath: dest.path) {
                try e.data.write(to: dest, options: [.atomic])
            }
        }
        library.restore(payload.snapshot)
    }

    struct BackupPayload: Codable {
        var snapshot: LibraryStore.Snapshot
        var version: Int = 1
        var exportedAt: Date = Date()
    }
    enum BackupError: Error { case badArchive }
}

// MARK: - Минимальный ZIP (stored): запись и чтение наших же архивов

enum ZipWriter {
    static func archive(entries: [(name: String, data: Data)]) -> Data {
        var out = Data()
        var central: [(name: Data, crc: UInt32, size: Int, offset: Int)] = []
        for (name, data) in entries {
            let nameData = Data(name.utf8)
            let crc = CRC32.compute(data)
            let offset = out.count
            append32(&out, 0x04034b50)          // local header
            append16(&out, 20)                   // version needed
            append16(&out, 0x0800)               // UTF-8 flag
            append16(&out, 0)                    // stored
            append16(&out, 0); append16(&out, 0) // time/date
            append32(&out, crc)
            append32(&out, UInt32(data.count))
            append32(&out, UInt32(data.count))
            append16(&out, UInt16(nameData.count))
            append16(&out, 0)
            out.append(nameData)
            out.append(data)
            central.append((nameData, crc, data.count, offset))
        }
        let cdStart = out.count
        for c in central {
            append32(&out, 0x02014b50)
            append16(&out, 20); append16(&out, 20)
            append16(&out, 0x0800); append16(&out, 0)
            append16(&out, 0); append16(&out, 0)
            append32(&out, c.crc)
            append32(&out, UInt32(c.size)); append32(&out, UInt32(c.size))
            append16(&out, UInt16(c.name.count))
            append16(&out, 0); append16(&out, 0); append16(&out, 0); append16(&out, 0)
            append32(&out, 0)
            append32(&out, UInt32(c.offset))
            out.append(c.name)
        }
        let cdSize = out.count - cdStart
        append32(&out, 0x06054b50)
        append16(&out, 0); append16(&out, 0)
        append16(&out, UInt16(central.count)); append16(&out, UInt16(central.count))
        append32(&out, UInt32(cdSize)); append32(&out, UInt32(cdStart))
        append16(&out, 0)
        return out
    }
    private static func append16(_ d: inout Data, _ v: UInt16) { d.append(UInt8(v & 0xff)); d.append(UInt8((v >> 8) & 0xff)) }
    private static func append32(_ d: inout Data, _ v: UInt32) { for s in [0,8,16,24] { d.append(UInt8((v >> UInt32(s)) & 0xff)) } }
}

enum ZipReader {
    static func entries(from data: Data) throws -> [(name: String, data: Data)] {
        let bytes = [UInt8](data)
        var result: [(String, Data)] = []
        var i = 0
        func u16(_ p: Int) -> Int { Int(bytes[p]) | Int(bytes[p + 1]) << 8 }
        func u32(_ p: Int) -> Int { Int(bytes[p]) | Int(bytes[p + 1]) << 8 | Int(bytes[p + 2]) << 16 | Int(bytes[p + 3]) << 24 }
        while i + 30 <= bytes.count {
            let sig = u32(i)
            if sig != 0x04034b50 { break }
            let flags = u16(i + 6)
            let method = u16(i + 8)
            var compSize = u32(i + 18)
            let nameLen = u16(i + 26)
            let extraLen = u16(i + 28)
            var p = i + 30
            guard p + nameLen <= bytes.count else { throw BackupManager.BackupError.badArchive }
            let name = String(bytes: bytes[p..<(p + nameLen)], encoding: .utf8) ?? ""
            p += nameLen + extraLen
            if flags & 0x08 != 0 { throw BackupManager.BackupError.badArchive } // data descriptor не поддержан
            guard method == 0 else { throw BackupManager.BackupError.badArchive } // только stored (наши архивы)
            guard p + compSize <= bytes.count else { throw BackupManager.BackupError.badArchive }
            let payload = Data(bytes[p..<(p + compSize)])
            if !name.isEmpty && !name.hasSuffix("/") { result.append((name, payload)) }
            p += compSize
            _ = compSize; compSize = 0
            i = p
        }
        if result.isEmpty { throw BackupManager.BackupError.badArchive }
        return result
    }
}

enum CRC32 {
    static func compute(_ data: Data) -> UInt32 {
        var crc: UInt32 = 0xFFFFFFFF
        for b in data {
            crc ^= UInt32(b)
            for _ in 0..<8 { crc = (crc >> 1) ^ (0xEDB88320 & (0 &- (crc & 1))) }
        }
        return crc ^ 0xFFFFFFFF
    }
}
