import Foundation
import SwiftUI
import UniformTypeIdentifiers
import UIKit
import CoreImage
import CoreImage.CIFilterBuiltins
import Network

// MARK: - «Вечеринка / Общая очередь»: лёгкий HTTP-сервер NWListener + QR
// Работает в одной Wi-Fi/точке доступа на бесплатной подписи: гости подключаются
// по прямому IP из QR, дополнительное приложение не нужно (страница в браузере).

final class PartyServer {
    static let shared = PartyServer()
    private init() {}
    private var listener: NWListener?
    private(set) var port: UInt16?
    var onAddTrack: ((String) -> Void)?

    func start() -> String? {
        guard listener == nil else { return urlString }
        let params: NWParameters = NWParameters.tcp
        params.allowLocalEndpointReuse = true
        guard let l = try? NWListener(using: params, port: NWEndpoint.Port(integerLiteral: 0)) else { return nil }
        l.newConnectionHandler = { [weak self] conn in self?.handle(conn) }
        l.start(queue: .global(qos: .userInitiated))
        listener = l
        for _ in 0..<20 {
            if let p = l.port?.rawValue { port = p; break }
            Thread.sleep(forTimeInterval: 0.1)
        }
        return urlString
    }
    func stop() { listener?.cancel(); listener = nil; port = nil }
    var urlString: String? {
        guard let port, let ip = localIPv4() else { return nil }
        return "http://\(ip):\(port)/"
    }
    private func localIPv4() -> String? {
        var addr: sockaddr_in?
        var ifaddr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddr) == 0, let first = ifaddr else { return nil }
        defer { freeifaddrs(ifaddr) }
        var ptr = first
        while true {
            let name = String(cString: ptr.pointee.ifa_name)
            let sinPtr = ptr.pointee.ifa_addr
            if (name.hasPrefix("en") || name.hasPrefix("pdap")), let sinPtr, sinPtr.pointee.sa_family == UInt8(AF_INET) {
                addr = unsafeBitCast(sinPtr, to: UnsafeMutablePointer<sockaddr_in>.self).pointee
                break
            }
            guard let next = ptr.pointee.ifa_next else { break }
            ptr = next
        }
        guard var a = addr else { return nil }
        var buf = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
        inet_ntop(AF_INET, &a.sin_addr, &buf, socklen_t(INET_ADDRSTRLEN))
        return String(cString: buf)
    }
    private func handle(_ conn: NWConnection) {
        conn.start(queue: .global(qos: .userInitiated))
        conn.receive(minimumIncompleteLength: 1, maximumLength: 16384) { [weak self] data, _, _, _ in
            defer { conn.cancel() }
            guard let self, let data, let req = String(data: data, encoding: .utf8) else { return }
            let body = self.webPage(request: req)
            conn.send(content: Data(body.utf8), completion: .contentProcessed { _ in })
        }
    }
    private func webPage(request: String) -> String {
        if let range = request.range(of: "add=") {
            let rest = request[range.upperBound...]
            let end = rest.firstIndex(of: "&") ?? rest.firstIndex(of: " ") ?? rest.endIndex
            let raw = String(rest[..<end])
            if let decoded = raw.replacingOccurrences(of: "+", with: " ").removingPercentEncoding, !decoded.trimmingCharacters(in: .whitespaces).isEmpty {
                onAddTrack?(decoded)
            }
        }
        let nowPlaying = AudioEngine.shared.current.map { "\($0.artist) — \($0.title)" } ?? "—"
        return """
        HTTP/1.1 200 OK\r\nContent-Type: text/html; charset=utf-8\r\nConnection: close\r\n\r\n
        <!doctype html><meta charset=utf-8><meta name=viewport content="width=device-width,initial-scale=1"><title>Вечеринка — Музыка</title>
        <body style="font-family:-apple-system;background:#111;color:#fff;padding:24px;max-width:560px;margin:auto">
        <h1>🎉 Вечеринка</h1><p>Сейчас играет: <b>\(nowPlaying)</b></p>
        <p>Добавьте трек в общую очередь:</p>
        <form method=get><input name=add style="width:100%;box-sizing:border-box;padding:12px;font-size:18px;border-radius:10px;border:0" placeholder="Исполнитель — Название">
        <button style="margin-top:12px;padding:12px 20px;font-size:18px;border-radius:10px;border:0;background:#fa233b;color:#fff;width:100%">Добавить в очередь</button></form>
        <p style="opacity:.6">Трек появится в очереди на iPhone хозяина.</p></body>
        """
    }
}

struct PartyView: View {
    @ObservedObject var audio: AudioEngine
    @EnvironmentObject var library: LibraryStore
    @Environment(\.dismiss) private var dismiss
    @State private var urlText: String?
    @State private var qr: UIImage?
    @State private var addedCount = 0
    @State private var lastAdded = ""

    var body: some View {
        NavigationStack {
            VStack(spacing: 16) {
                Text("Гости сканируют QR или открывают ссылку и добавляют треки в общую очередь. Телефоны — в одной Wi-Fi сети или точке доступа.")
                    .font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.center)
                if let qr {
                    Image(uiImage: qr).resizable().interpolation(.none).frame(width: 220, height: 220)
                        .background(.white).clipShape(RoundedRectangle(cornerRadius: 12))
                }
                Text(urlText ?? "Запуск сервера…").font(.caption).textSelection(.enabled)
                Text("Добавлено треков: \(addedCount)").font(.subheadline)
                if !lastAdded.isEmpty { Text("Последний: \(lastAdded)").font(.caption).foregroundStyle(.secondary) }
                if let u = urlText, let url = URL(string: u) {
                    ShareLink(item: url) { Label("Поделиться ссылкой", systemImage: "square.and.arrow.up") }
                }
                Spacer()
            }
            .padding()
            .navigationTitle("Вечеринка")
            .toolbar { ToolbarItem(placement: .topBarTrailing) { Button("Готово") { PartyServer.shared.stop(); dismiss() } } }
            .onAppear {
                PartyServer.shared.onAddTrack = { query in
                    Task { @MainActor in
                        if let t = (try? await Catalog.searchSongs(query: query, limit: 1))?.first {
                            library.add([t]); audio.appendToQueue(t)
                            addedCount += 1; lastAdded = "\(t.artist) — \(t.title)"
                        }
                    }
                }
                urlText = PartyServer.shared.start()
                if let u = urlText { qr = qrImage(for: u) }
            }
            .onDisappear { PartyServer.shared.stop() }
        }
    }
}

struct CarModeView: View {
    @ObservedObject var audio: AudioEngine
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            VStack(spacing: 20) {
                HStack {
                    Button { dismiss() } label: { Image(systemName: "xmark.circle.fill").font(.title).foregroundStyle(.white.opacity(0.8)) }
                    Spacer()
                    Text("Авторежим").foregroundStyle(.white.opacity(0.8))
                    Spacer(); Color.clear.frame(width: 28, height: 28)
                }.padding()
                if let t = audio.current {
                    ArtworkView(url: t.artwork600, size: 260).shadow(radius: 30)
                    Text(t.title).font(.title.weight(.bold)).foregroundStyle(.white).lineLimit(1)
                    Text(t.artist).font(.title3).foregroundStyle(.white.opacity(0.7)).lineLimit(1)
                }
                HStack(spacing: 40) {
                    Button { audio.previous() } label: { Image(systemName: "backward.fill").font(.system(size: 52)).foregroundStyle(.white) }
                    Button { audio.togglePlayPause() } label: { Image(systemName: audio.isPlaying ? "pause.circle.fill" : "play.circle.fill").font(.system(size: 88)).foregroundStyle(.white) }
                    Button { audio.next() } label: { Image(systemName: "forward.fill").font(.system(size: 52)).foregroundStyle(.white) }
                }
                Text("\(fmtTime(audio.currentTime)) / \(fmtTime(audio.duration))").foregroundStyle(.white.opacity(0.7))
                Spacer()
            }
            .padding(.horizontal, 24)
            .gesture(DragGesture(minimumDistance: 40).onEnded { v in
                if v.translation.width < -70 { audio.next() }
                else if v.translation.width > 70 { audio.previous() }
                else if abs(v.translation.height) > 70 { audio.togglePlayPause() }
            })
        }
    }
}

func qrImage(for string: String) -> UIImage? {
    let filter = CIFilter.qrCodeGenerator()
    filter.setValue(string.data(using: .utf8), forKey: "inputMessage")
    filter.setValue("M", forKey: "inputCorrectionLevel")
    guard let img = filter.outputImage else { return nil }
    let scaled = img.transformed(by: CGAffineTransform(scaleX: 8, y: 8))
    let ctx = CIContext()
    guard let cg = ctx.createCGImage(scaled, from: scaled.extent) else { return nil }
    return UIImage(cgImage: cg)
}
