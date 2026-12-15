import SwiftUI
import UIKit

struct ArtworkView: View {
    let url: URL?
    var size: CGFloat = 56
    @State private var image: UIImage?
    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 6 * size / 56).fill(Color.secondary.opacity(0.15))
            if let image {
                Image(uiImage: image).resizable().scaledToFill()
            } else {
                Image(systemName: "music.note").foregroundStyle(.secondary)
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: 6 * size / 56))
        .task(id: url?.absoluteString) {
            image = nil
            guard let url else { return }
            if let data = try? await Net.getData(url) { image = UIImage(data: data) }
        }
    }
}

struct ArtworkColors: ViewModifier {
    let url: URL?
    @Binding var colors: [Color]
    @State private var loadedFor: String?
    func body(content: Content) -> some View {
        content.task(id: url?.absoluteString) {
            guard let url, loadedFor != url.absoluteString else { return }
            guard let data = try? await Net.getData(url), let img = UIImage(data: data), let avg = img.averageColor() else { return }
            withAnimation(.easeInOut(duration: 0.8)) {
                colors = [Color(uiColor: avg), Color(uiColor: avg.darker(by: 0.45)), Color(uiColor: avg.darker(by: 0.65))]
            }
            loadedFor = url.absoluteString
        }
    }
}
extension View { func artworkColors(_ url: URL?, _ c: Binding<[Color]>) -> some View { modifier(ArtworkColors(url: url, colors: c)) } }

extension UIImage {
    func averageColor() -> UIColor? {
        guard let cg = cgImage?.cropping(to: CGRect(x: 0, y: 0, width: min(size.width, 40), height: min(size.height, 40))) else { return nil }
        var px = [UInt8](repeating: 0, count: 4)
        let ctx = CGContext(data: &px, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        ctx?.draw(cg, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        return UIColor(red: CGFloat(px[0]) / 255, green: CGFloat(px[1]) / 255, blue: CGFloat(px[2]) / 255, alpha: 1)
    }
}
extension UIColor {
    func darker(by f: CGFloat) -> UIColor {
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        getRed(&r, green: &g, blue: &b, alpha: &a)
        func d(_ v: CGFloat) -> CGFloat { max(0, v * (1 - f)) }
        return UIColor(red: d(r), green: d(g), blue: d(b), alpha: a)
    }
}

func fmtTime(_ t: TimeInterval) -> String {
    guard t.isFinite, t >= 0 else { return "0:00" }
    let s = Int(t)
    return String(format: "%d:%02d", s / 60, s % 60)
}

struct TrackRow: View {
    let track: Track
    var isCurrent: Bool = false
    var onTap: () -> Void
    var onPlayNext: (() -> Void)? = nil
    var onPlayAfter: (() -> Void)? = nil
    var onAddToQueue: (() -> Void)? = nil
    var onDownload: (() -> Void)? = nil
    var onPin: (() -> Void)? = nil
    var onBan: (() -> Void)? = nil
    var onFavorite: (() -> Void)? = nil
    var isFavorite: Bool = false
    var isBanned: Bool = false

    var body: some View {
        HStack(spacing: 12) {
            ArtworkView(url: track.artwork600, size: 52)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(track.title).font(.body).lineLimit(1)
                        .foregroundStyle(isCurrent ? Color.accentColor : .primary)
                    if track.explicit {
                        Text("E").font(.system(size: 10, weight: .bold)).padding(.horizontal, 3).padding(.vertical, 1)
                            .background(Color.secondary.opacity(0.35)).clipShape(RoundedRectangle(cornerRadius: 3))
                    }
                    if track.isDownloaded {
                        Image(systemName: "arrow.down.circle.fill").font(.caption).foregroundStyle(.secondary)
                    }
                    if isFavorite {
                        Image(systemName: "heart.fill").font(.caption).foregroundStyle(Color.accentColor)
                    }
                }
                Text(track.artist).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer()
            Text(fmtTime(track.duration)).font(.caption).foregroundStyle(.secondary)
            Menu {
                if let onPlayNext { Button("Играть далее", systemImage: "text.line.first.and.arrowtriangle.forward") { onPlayNext() } }
                if let onPlayAfter { Button("Играть после", systemImage: "text.append") { onPlayAfter() } }
                if let onAddToQueue { Button("В очередь", systemImage: "list.bullet") { onAddToQueue() } }
                if let onDownload { Button("Скачать в офлайн", systemImage: "arrow.down") { onDownload() } }
                if let onPin { Button("Закрепить", systemImage: "pin") { onPin() } }
                if let onFavorite { Button(isFavorite ? "Убрать из избранного" : "В избранное", systemImage: "heart") { onFavorite() } }
                if let onBan { Button(isBanned ? "Снова предлагать" : "Не предлагать этот трек", systemImage: "hand.raised") { onBan() } }
            } label: {
                Image(systemName: "ellipsis").foregroundStyle(.secondary).padding(8)
            }
        }
        .padding(.vertical, 4)
        .contentShape(Rectangle())
        .onTapGesture { onTap() }
    }
}

struct MiniPlayerView: View {
    @ObservedObject var audio: AudioEngine
    var onOpen: () -> Void
    var body: some View {
        if let t = audio.current {
            HStack(spacing: 12) {
                ArtworkView(url: t.artwork600, size: 48)
                VStack(alignment: .leading, spacing: 1) {
                    Text(t.title).font(.subheadline.weight(.medium)).lineLimit(1)
                    Text(t.artist).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer()
                if audio.isResolving { ProgressView() }
                Button { audio.togglePlayPause() } label: {
                    Image(systemName: audio.isPlaying ? "pause.fill" : "play.fill").font(.title3)
                }
                Button { audio.next() } label: { Image(systemName: "forward.fill").font(.title3) }
            }
            .padding(.horizontal, 16).padding(.vertical, 10)
            .background(.ultraThinMaterial)
            .clipShape(RoundedRectangle(cornerRadius: 14))
            .padding(.horizontal, 12).padding(.bottom, 4)
            .shadow(radius: 8, y: 4)
            .simultaneousGesture(DragGesture(minimumDistance: 18).onEnded { v in
                if v.translation.height < -35 { onOpen() }
                else if v.translation.width < -45 { audio.next() }
                else if v.translation.width > 45 { audio.previous() }
            })
            .onTapGesture { onOpen() }
        }
    }
}

enum LyricsMode: String, CaseIterable { case original = "Оригинал"; case translation = "Перевод"; case pronunciation = "Произношение" }

struct LyricsView: View {
    let lines: [LyricLine]
    let plain: String?
    let currentTime: TimeInterval
    var displayTexts: [String]? = nil   // перевод/произношение построчно, иначе оригиналы
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if !lines.isEmpty {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 14) {
                            ForEach(Array(lines.enumerated()), id: \.element.id) { idx, line in
                                let active = (line.time <= currentTime + 0.3) && (idx + 1 >= lines.count || lines[idx + 1].time > currentTime + 0.3)
                                Group {
                                    if let words = line.words, displayTexts == nil, !words.isEmpty {
                                        wordLine(words: words, currentTime: currentTime, active: active)
                                    } else {
                                        Text(displayText(idx, line))
                                            .font(.title3.weight(active ? .bold : .regular))
                                            .foregroundStyle(active ? .white : .white.opacity(0.45))
                                    }
                                }
                                .id(line.id)
                            }
                        }
                        .padding(.horizontal, 28).padding(.vertical, 20)
                    }
                    .onChange(of: currentTime) { _, t in
                        if let cur = lines.last(where: { $0.time <= t + 0.3 }) {
                            withAnimation(.easeInOut(duration: 0.4)) { proxy.scrollTo(cur.id, anchor: .center) }
                        }
                    }
                }
            } else if let plain {
                ScrollView {
                    Text(plain).font(.body).foregroundStyle(.white.opacity(0.9))
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 28).padding(.vertical, 20)
                }
            } else {
                VStack { Spacer(); Text("Текст не найден").foregroundStyle(.white.opacity(0.6)); Spacer() }
            }
        }
    }
    private func displayText(_ idx: Int, _ line: LyricLine) -> String {
        if let dt = displayTexts, dt.indices.contains(idx), !dt[idx].isEmpty { return dt[idx] }
        return line.text.isEmpty ? "♪" : line.text
    }
    private func wordLine(words: [LyricWord], currentTime: TimeInterval, active: Bool) -> some View {
        var result = Text("")
        for w in words {
            let on = w.time <= currentTime
            result = result + Text(w.text + " ").foregroundColor(on ? .white : .white.opacity(0.45))
        }
        return result.font(.title3.weight(active ? .bold : .regular))
    }
}
