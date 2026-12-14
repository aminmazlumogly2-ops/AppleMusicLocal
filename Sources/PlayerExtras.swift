import SwiftUI
import AVFoundation
import Photos

struct EQSheetView: View {
    @ObservedObject var audio: AudioEngine
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        NavigationStack {
            Form {
                Section("Пресет") {
                    Picker("Эквалайзер", selection: $audio.eqPreset) {
                        ForEach(EQPreset.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                    }
                }
                Section("10-полосный параметрический эквалайзер") {
                    ForEach(0..<10, id: \.self) { band in
                        HStack(spacing: 10) {
                            Text(bandLabel(AudioEngine.eqFrequencies[band])).font(.caption).frame(width: 44, alignment: .leading)
                            Slider(value: Binding(
                                get: { Double(audio.eqPreset == .custom ? audio.manualGains[band] : audio.eqPreset.gains[band]) },
                                set: { audio.setManualGain(band: band, value: Float($0)) }), in: -12...12, step: 0.5)
                            Text("\(Int(audio.eqPreset == .custom ? audio.manualGains[band] : audio.eqPreset.gains[band])) дБ").font(.caption2).frame(width: 40)
                        }
                    }
                    if audio.eqPreset != .custom {
                        Text("Двигайте ползунок — пресет переключится на ручной режим.").font(.caption).foregroundStyle(.secondary)
                    }
                }
                Section("Обработка") {
                    Toggle("Sound Check (автовыравнивание громкости)", isOn: $audio.soundCheckEnabled)
                    Toggle("Пространственное звучание", isOn: $audio.spatialEnabled)
                    Toggle("AutoMix (подгонка темпа и переходы)", isOn: $audio.automixEnabled)
                    VStack(alignment: .leading) {
                        Text("Crossfade: \(Int(audio.crossfadeSeconds)) сек").font(.subheadline)
                        Slider(value: $audio.crossfadeSeconds, in: 0...12, step: 1)
                    }
                    if !audio.bpmEnabledNote.isEmpty {
                        Text(audio.bpmEnabledNote).font(.caption).foregroundStyle(.secondary)
                    }
                }
                Section("Sing — подавление вокала") {
                    Toggle("Sing включён", isOn: $audio.singEnabled)
                    VStack(alignment: .leading) {
                        Text("Громкость голоса в минусе").font(.subheadline)
                        Slider(value: $audio.singVoice, in: 0...1)
                        Text("Слева — вокал подавлен полностью, справа — исходный микс. Бас и верх сохраняются.").font(.caption).foregroundStyle(.secondary)
                    }
                }
                Section {
                    Text("Цепочка: два плеера → TimePitch ×2 → миксер → 10-полосный EQ → Delay/Reverb → компрессор+лимитер → выход. Узлы не отключаются — только bypass и плавные паузы громкости.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            .navigationTitle("Эквалайзер и DSP")
            .toolbar { ToolbarItem(placement: .topBarTrailing) { Button("Готово") { dismiss() } } }
        }
    }
    private func bandLabel(_ f: Float) -> String { f >= 1000 ? "\(Int(f/1000))к" : "\(Int(f))" }
}

struct HapticsSheetView: View {
    @ObservedObject var haptics = HapticsEngine.shared
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        NavigationStack {
            Form {
                Toggle("Music Haptics", isOn: $haptics.enabled)
                Picker("Источник пульса", selection: $haptics.modeVocalsOnly) {
                    Text("Весь микс").tag(false)
                    Text("Только вокал").tag(true)
                }
                .pickerStyle(.segmented)
                Picker("Интенсивность", selection: $haptics.intensity) {
                    Text("Слабая").tag(0.33)
                    Text("Средняя").tag(0.66)
                    Text("Сильная").tag(1.0)
                }
                .pickerStyle(.segmented)
                Section {
                    Text("Пульс строится из живой амплитуды и доли середины спектра аудиобуфера. При блокировке экрана движок ставится на паузу и возобновляется при возврате.").font(.caption).foregroundStyle(.secondary)
                }
            }
            .navigationTitle("Music Haptics")
            .toolbar { ToolbarItem(placement: .topBarTrailing) { Button("Готово") { dismiss() } } }
        }
    }
}

// MARK: - Selfie Sing (видеокараоке на фронтальную камеру под минус)

final class SelfieRecorder: NSObject, AVCaptureFileOutputRecordingDelegate, ObservableObject {
    let session = AVCaptureSession()
    private let movieOutput = AVCaptureMovieFileOutput()
    @Published var isRecording = false
    @Published var saved = false
    private var outputURL: URL?

    func configure() {
        session.beginConfiguration()
        defer { session.commitConfiguration() }
        guard let device = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .front),
              let input = try? AVCaptureDeviceInput(device: device),
              session.canAddInput(input), session.canAddOutput(movieOutput) else { return }
        session.addInput(input); session.addOutput(movieOutput)
        if let mic = AVCaptureDevice.default(for: .audio), let micInput = try? AVCaptureDeviceInput(device: mic), session.canAddInput(micInput) {
            session.addInput(micInput)
        }
    }
    func startSession() { Task.detached { self.session.startRunning() } }
    func stopSession() { Task.detached { if self.session.isRunning { self.session.stopRunning() } } }

    func toggleRecording() { isRecording ? stop() : start() }
    func start() {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("selfie-sing-\(Int(Date().timeIntervalSince1970)).mov")
        outputURL = url
        if movieOutput.isRecording { return }
        movieOutput.startRecording(to: url, outputFileType: .mov, recordingDelegate: self)
        isRecording = true
    }
    func stop() {
        if movieOutput.isRecording { movieOutput.stopRecording() }
        isRecording = false
    }
    func captureOutput(_ output: AVCaptureFileOutput, didFinishRecordingTo outputFileURL: URL, from connections: [AVCaptureConnection], error: Error?) {
        guard error == nil, let url = outputURL else { return }
        PHPhotoLibrary.requestAuthorization(for: .addOnly) { status in
            guard status == .authorized || status == .limited else { return }
            PHPhotoLibrary.shared().performChanges({
                let req = PHAssetChangeRequest.creationRequestForAssetFromVideo(atFileURL: url)
                _ = req
            }) { ok, _ in
                DispatchQueue.main.async { self.saved = ok }
            }
        }
    }
}

struct PreviewView: UIViewRepresentable {
    let session: AVCaptureSession
    func makeUIView(context: Context) -> UIView {
        let v = UIView()
        let layer = AVCaptureVideoPreviewLayer(session: session)
        layer.videoGravity = .resizeAspectFill
        v.layer.addSublayer(layer)
        return v
    }
    func updateUIView(_ uiView: UIView, context: Context) {
        if let layer = uiView.layer.sublayers?.first as? AVCaptureVideoPreviewLayer { layer.frame = uiView.bounds }
    }
}

struct SelfieSingView: View {
    @ObservedObject var audio: AudioEngine
    var lines: [LyricLine]
    @StateObject private var recorder = SelfieRecorder()
    @State private var permissionText = ""
    @Environment(\.dismiss) private var dismiss

    private var currentLineText: String {
        guard let line = lines.last(where: { $0.time <= audio.currentTime + 0.3 }) else { return "" }
        return line.text
    }

    var body: some View {
        NavigationStack {
            ZStack {
                PreviewView(session: recorder.session).ignoresSafeArea()
                VStack {
                    Spacer()
                    if !currentLineText.isEmpty {
                        Text(currentLineText)
                            .font(.title.weight(.bold)).foregroundStyle(.white)
                            .padding().background(.black.opacity(0.45)).clipShape(RoundedRectangle(cornerRadius: 12))
                            .padding(.horizontal)
                    }
                    HStack(spacing: 16) {
                        Button { recorder.toggleRecording() } label: {
                            Label(recorder.isRecording ? "Стоп и сохранить" : "Запись видео", systemImage: recorder.isRecording ? "stop.circle.fill" : "video.circle.fill")
                                .font(.headline)
                        }
                        .buttonStyle(.borderedProminent).tint(recorder.isRecording ? .red : .accentColor)
                    }
                    .padding()
                    if recorder.saved { Text("Сохранено в Фото").font(.footnote).foregroundStyle(.green).padding(.bottom) }
                    if !permissionText.isEmpty { Text(permissionText).font(.caption).foregroundStyle(.yellow).padding(.horizontal).padding(.bottom) }
                }
            }
            .navigationTitle("Selfie Sing")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .topBarTrailing) { Button("Готово") { recorder.stop(); recorder.stopSession(); dismiss() } } }
            .task {
                let cam = await AVCaptureDevice.requestAccess(for: .video)
                let mic = await AVCaptureDevice.requestAccess(for: .audio)
                if !cam || !mic { permissionText = "Нужны разрешения на камеру и микрофон (Настройки → Музыка)." }
                recorder.configure()
                recorder.startSession()
            }
            .onDisappear { recorder.stopSession() }
        }
    }
}

struct SingSheetView: View {
    @ObservedObject var audio: AudioEngine
    @Environment(\.dismiss) private var dismiss
    @State private var showSelfie = false
    var lines: [LyricLine] = []
    var body: some View {
        NavigationStack {
            Form {
                Toggle("Sing (минус центра)", isOn: $audio.singEnabled)
                VStack(alignment: .leading) {
                    Text("Громкость голоса").font(.subheadline)
                    Slider(value: $audio.singVoice, in: 0...1)
                    Text("Полосовой подавитель 250–3500 Гц: бас ниже 250 Гц и верх выше 4 кГц не трогаем.").font(.caption).foregroundStyle(.secondary)
                }
                Button { showSelfie = true } label: { Label("Selfie Sing — видео на фронтальную камеру", systemImage: "video.fill") }
            }
            .navigationTitle("Sing")
            .toolbar { ToolbarItem(placement: .topBarTrailing) { Button("Готово") { dismiss() } } }
            .sheet(isPresented: $showSelfie) { SelfieSingView(audio: audio, lines: lines) }
        }
    }
}
