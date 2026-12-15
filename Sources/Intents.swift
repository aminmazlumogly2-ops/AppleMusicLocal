import Foundation
import UIKit
import AppIntents

struct PlayQueryIntent: AppIntent {
    static var title: LocalizedStringResource = "Сыграть запрос"
    static var description = IntentDescription("Ищет треки по запросу и играет первый найденный")
    @Parameter(title: "Запрос") var query: String
    @MainActor
    func perform() async throws -> some IntentResult {
        let found = (try? await Catalog.searchSongs(query: query, limit: 20)) ?? []
        guard let first = found.first else { return .result() }
        AudioEngine.shared.playQueue(found, startAt: 0, sourceName: query)
        _ = first
        return .result()
    }
}

struct PlayMyWaveIntent: AppIntent {
    static var title: LocalizedStringResource = "Моя волна"
    static var description = IntentDescription("Запускает локальную подборку «Моя волна» по вкусам")
    @MainActor
    func perform() async throws -> some IntentResult {
        let library = LibraryStore()
        let tracks = await RecommendationEngine.myWave(library: library)
        if !tracks.isEmpty { AudioEngine.shared.playQueue(tracks, startAt: 0, sourceName: "Моя волна") }
        return .result()
    }
}

struct OpenPartyIntent: AppIntent {
    static var title: LocalizedStringResource = "Вечеринка"
    static var description = IntentDescription("Открывает приложение на экране Вечеринки (QR для гостей)")
    @MainActor
    func perform() async throws -> some IntentResult {
        if let url = URL(string: "musicapp://party") {
            await UIApplication.shared.open(url)
        }
        return .result()
    }
}

struct OpenCarModeIntent: AppIntent {
    static var title: LocalizedStringResource = "Авторежим"
    static var description = IntentDescription("Открывает крупный Авторежим для дороги")
    @MainActor
    func perform() async throws -> some IntentResult {
        if let url = URL(string: "musicapp://automode") {
            await UIApplication.shared.open(url)
        }
        return .result()
    }
}

struct MusicShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: PlayMyWaveIntent(), phrases: [
            "Сыграй мою волну в Музыке",
            "Моя волна в \(.applicationName)",
            "Play my wave in \(.applicationName)"
        ], shortTitle: "Моя волна", systemImageName: "waveform.path.ecg")
        AppShortcut(intent: PlayQueryIntent(), phrases: [
            "Сыграй запрос в Музыке",
            "Play in \(.applicationName)"
        ], shortTitle: "Сыграть запрос", systemImageName: "play.fill")
        AppShortcut(intent: OpenPartyIntent(), phrases: [
            "Вечеринка в Музыке",
            "Party in \(.applicationName)"
        ], shortTitle: "Вечеринка", systemImageName: "qrcode")
        AppShortcut(intent: OpenCarModeIntent(), phrases: [
            "Авторежим в Музыке",
            "Car mode in \(.applicationName)"
        ], shortTitle: "Авторежим", systemImageName: "car.fill")
    }
}
