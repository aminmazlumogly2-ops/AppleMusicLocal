import Foundation

/// Live Activities / виджеты доступны только в профиле FullWithWidgets
/// (макрос FULL_WIDGETS, см. Tools/make_full_project.py и Widgets/).
/// В профиле SingleAppID методы — честный no-op: виджетного расширения нет,
/// и ничего не падает по App Groups (контейнер вообще не используется).
final class LiveActivityManager {
    static let shared = LiveActivityManager()
    private init() {}

    func update(title: String, artist: String, isPlaying: Bool, currentTime: TimeInterval, duration: TimeInterval) {
        #if FULL_WIDGETS
        FullLiveActivity.update(title: title, artist: artist, isPlaying: isPlaying, currentTime: currentTime, duration: duration)
        #endif
    }
    func endAll() {
        #if FULL_WIDGETS
        FullLiveActivity.endAll()
        #endif
    }
}

#if FULL_WIDGETS
import ActivityKit

enum FullLiveActivity {
    static func update(title: String, artist: String, isPlaying: Bool, currentTime: TimeInterval, duration: TimeInterval) {
        let state = MusicActivityAttributes.ContentState(title: title, artist: artist, isPlaying: isPlaying, currentTime: currentTime, duration: duration)
        let content = ActivityContent(state: state, staleDate: nil)
        Task {
            if let activity = Activity<MusicActivityAttributes>.activities.first {
                await activity.update(content)
            } else if ActivityAuthorizationInfo().areActivitiesEnabled {
                _ = try? Activity<MusicActivityAttributes>.request(attributes: MusicActivityAttributes(), content: content)
            }
        }
    }
    static func endAll() {
        Task {
            for activity in Activity<MusicActivityAttributes>.activities {
                await activity.end(nil, dismissalPolicy: .immediate)
            }
        }
    }
}
#endif
