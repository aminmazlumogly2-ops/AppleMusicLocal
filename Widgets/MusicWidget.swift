import WidgetKit
import SwiftUI
import ActivityKit

public struct MusicActivityAttributes: ActivityAttributes {
    public struct ContentState: Codable, Hashable {
        public var title: String
        public var artist: String
        public var isPlaying: Bool
        public var currentTime: TimeInterval
        public var duration: TimeInterval
    }
    public init() {}
}

struct MusicEntry: TimelineEntry {
    let date: Date
}

struct MusicProvider: TimelineProvider {
    func placeholder(in context: Context) -> MusicEntry { MusicEntry(date: Date()) }
    func getSnapshot(in context: Context, completion: @escaping (MusicEntry) -> Void) { completion(MusicEntry(date: Date())) }
    func getTimeline(in context: Context, completion: @escaping (Timeline<MusicEntry>) -> Void) {
        let entry = MusicEntry(date: Date())
        completion(Timeline(entries: [entry], policy: .after(Date().addingTimeInterval(15 * 60))))
    }
}

struct MusicWidgetView: View {
    var entry: MusicEntry
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Image(systemName: "music.quarternote.3")
                    .foregroundStyle(.white)
                    .padding(7)
                    .background(LinearGradient(colors: [Color(red: 1.0, green: 0.18, blue: 0.33), Color(red: 0.98, green: 0.14, blue: 0.23)], startPoint: .topLeading, endPoint: .bottomTrailing))
                    .clipShape(RoundedRectangle(cornerRadius: 8))
                Text("Музыка").font(.headline)
            }
            Text("Нажмите, чтобы открыть «Мою волну»").font(.caption).foregroundStyle(.secondary)
        }
        .padding()
        .widgetURL(URL(string: "musicapp://wave"))
    }
}

struct MusicLiveActivityView: View {
    let attributes: MusicActivityAttributes
    let state: MusicActivityAttributes.ContentState
    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: state.isPlaying ? "music.quarternote.3" : "pause.circle.fill")
                .font(.title2).foregroundStyle(Color(red: 0.98, green: 0.14, blue: 0.23))
            VStack(alignment: .leading, spacing: 2) {
                Text(state.title).font(.headline).lineLimit(1)
                Text(state.artist).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer()
            Text(state.isPlaying ? "Играет" : "Пауза").font(.caption2).foregroundStyle(.secondary)
        }
        .padding()
    }
}

@main
struct MusicWidgetBundle: WidgetBundle {
    var body: some Widget {
        StaticConfiguration(kind: "MusicWidget", provider: MusicProvider()) { entry in
            MusicWidgetView(entry: entry)
        }
        .configurationDisplayName("Музыка")
        .description("Быстрый запуск «Моей волны»")
        .supportedFamilies([.systemSmall, .systemMedium])

        ActivityConfiguration(for: MusicActivityAttributes.self) { context in
            MusicLiveActivityView(attributes: context.attributes, state: context.state)
                .activityBackgroundTint(Color.black.opacity(0.85))
                .activitySystemActionForegroundColor(.white)
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    Text(context.state.title).lineLimit(1)
                }
                DynamicIslandExpandedRegion(.trailing) {
                    Image(systemName: context.state.isPlaying ? "music.note" : "pause.fill")
                }
                DynamicIslandExpandedRegion(.bottom) {
                    Text(context.state.artist).lineLimit(1)
                }
            } compactLeading: {
                Image(systemName: "music.note")
            } compactTrailing: {
                Text(context.state.isPlaying ? "▶" : "❚❚")
            } minimal: {
                Image(systemName: "music.note")
            }
        }
    }
}
