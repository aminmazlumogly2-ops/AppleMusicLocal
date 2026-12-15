import Foundation
import AVFoundation
import MediaPlayer
import UIKit
import SwiftUI
import Combine

enum EQPreset: String, CaseIterable {
    case off = "Без обработки"
    case bass = "Бас-буст"
    case vocal = "Вокал"
    case crystal = "Кристальный"
    case dance = "Танцевальная"
    case acoustic = "Акустика"
    case custom = "Настройка вручную"
    var gains: [Float] {
        switch self {
        case .off: return Array(repeating: 0, count: 10)
        case .bass: return [7,6,4,1,0,-1,-1,0,1,2]
        case .vocal: return [-2,-1,0,2,4,5,4,3,1,0]
        case .crystal: return [-1,0,1,0,1,2,3,4,6,7]
        case .dance: return [5,4,2,0,1,2,1,0,2,4]
        case .acoustic: return [2,2,1,2,3,2,1,1,2,3]
        case .custom: return Array(repeating: 0, count: 10)
        }
    }
}

extension AudioEngine {
    static let eqFrequencies: [Float] = [32,64,125,250,500,1000,2000,4000,8000,16000]
}

final class AudioEngine: NSObject, ObservableObject {
    static let shared = AudioEngine()
    @Published var current: Track?
    @Published var isPlaying = false
    @Published var currentTime: TimeInterval = 0
    @Published var duration: TimeInterval = 0
    @Published var shuffle = false
    @Published var repeatMode = 0
    @Published var eqPreset: EQPreset = .off { didSet { if eqPreset != .custom { manualGains = eqPreset.gains }; applyEQ() } }
    @Published var manualGains: [Float] = Array(repeating: 0, count: 10) { didSet { applyEQ() } }
    @Published var queue: [Track] = []
    @Published var queueSourceName: String = "Очередь"
    @Published var errorMessage: String?
    @Published var streamChoices: [StreamResolver.Choice] = []
    @Published var singEnabled = false { didSet { applyEQ() } }
    @Published var singVoice: Float = 0.35 { didSet { applyEQ() } }
    @Published var spatialEnabled = false { didSet { applySpatial() } }
    @Published var soundCheckEnabled = true
    @Published var crossfadeSeconds: Double = 0
    @Published var automixEnabled = false
    @Published var bpmEnabledNote = ""

    var volume: Float = 0.7 { didSet { applyVolume() } }
    var isResolving = false

    let engine = AVAudioEngine()
    let playerA = AVAudioPlayerNode()
    let playerB = AVAudioPlayerNode()
    let tpA = AVAudioUnitTimePitch()
    let tpB = AVAudioUnitTimePitch()
    let mixer = AVAudioMixerNode()
    let eq = AVAudioUnitEQ(numberOfBands: 10)
    let delayNode = AVAudioUnitDelay()
    let reverbNode = AVAudioUnitReverb()
    let dynamics: AVAudioUnitEffect = {
        var desc = AudioComponentDescription()
        desc.componentType = kAudioUnitType_Effect
        desc.componentSubType = OSType(0x636d7072) // 'cmpr' AUCompressor
        desc.componentManufacturer = kAudioUnitManufacturer_Apple
        desc.componentFlags = 0; desc.componentFlagsMask = 0
        return AVAudioUnitEffect(audioComponentDescription: desc)
    }()
    var useB = false
    var activeFile: AVAudioFile?
    var inactiveFile: AVAudioFile?
    var loadToken = 0
    var tokenA = 0
    var tokenB = 0
    var basePosition: TimeInterval = 0
    var playStartedAt: Date?
    var playRate: Float = 1
    private var timer: Timer?
    var artworkImage: UIImage?
    var soundCheckGains: [String: Float] = [:]
    var bpmCache: [String: Double] = [:]
    var preparedNextToken: Int?
    var preparingNext = false

    // амплитуда для Haptics (пишется из tap в фоновой очереди)
    private let ampLock = NSLock()
    private var _amplitude: Float = 0
    private var _midRatio: Float = 0
    var amplitudeLevel: (amp: Float, mid: Float) {
        ampLock.lock(); defer { ampLock.unlock() }; return (_amplitude, _midRatio)
    }
    func setAmplitude(_ a: Float, mid: Float) {
        ampLock.lock(); _amplitude = a; _midRatio = mid; ampLock.unlock()
    }

    override init() {
        super.init()
        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.playback, mode: .default, options: [])
        try? session.setActive(true)
        buildGraph()
        loadPersistedAnalysis()
        setupRemoteCommands()
        NotificationCenter.default.addObserver(self, selector: #selector(handleInterruption), name: AVAudioSession.interruptionNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(handleRouteChange), name: AVAudioSession.routeChangeNotification, object: nil)
        startTimer()
    }

    var activePlayer: AVAudioPlayerNode { useB ? playerB : playerA }
    var inactivePlayer: AVAudioPlayerNode { useB ? playerA : playerB }
    var activeTP: AVAudioUnitTimePitch { useB ? tpB : tpA }
    var inactiveTP: AVAudioUnitTimePitch { useB ? tpA : tpB }

    private func buildGraph() {
        engine.attach(playerA); engine.attach(playerB)
        engine.attach(tpA); engine.attach(tpB)
        engine.attach(mixer); engine.attach(eq)
        engine.attach(delayNode); engine.attach(reverbNode); engine.attach(dynamics)
        let fmt = engine.outputNode.inputFormat(forBus: 0)
        engine.connect(playerA, to: tpA, format: nil)
        engine.connect(playerB, to: tpB, format: nil)
        engine.connect(tpA, to: mixer, format: nil)
        engine.connect(tpB, to: mixer, format: nil)
        engine.connect(mixer, to: eq, format: nil)
        engine.connect(eq, to: delayNode, format: nil)
        engine.connect(delayNode, to: reverbNode, format: nil)
        engine.connect(reverbNode, to: dynamics, format: nil)
        engine.connect(dynamics, to: engine.mainMixerNode, format: fmt)
        for (i, f) in Self.eqFrequencies.enumerated() {
            eq.bands[i].frequency = f; eq.bands[i].bandwidth = 1.0
            eq.bands[i].filterType = .parametric; eq.bands[i].bypass = false; eq.bands[i].gain = 0
        }
        delayNode.delayTime = 0.28; delayNode.feedback = 18; delayNode.lowPassCutoff = 6000; delayNode.wetDryMix = 18; delayNode.bypass = true
        reverbNode.loadFactoryPreset(.mediumHall); reverbNode.wetDryMix = 25; reverbNode.bypass = true
        setDynamicsParam("threshold", -16); setDynamicsParam("headRoom", 6)
        setDynamicsParam("attackTime", 0.005); setDynamicsParam("releaseTime", 0.25)
        setDynamicsParam("masterGain", 0); setDynamicsParam("compressionAmount", 0.55)
        // Tap на mixer: анализ амплитуды/середины для Haptics в фоновой очереди
        mixer.installTap(onBus: 0, bufferSize: 1024, format: mixer.outputFormat(forBus: 0)) { [weak self] (buffer: AVAudioPCMBuffer, time: AVAudioTime) in
            guard let self else { return }
            let ch = buffer.channelData?[0]
            let frames = Int(buffer.frameLength)
            guard let ch, frames > 0 else { return }
            var sum: Float = 0; var peak: Float = 0
            for i in 0..<frames { let v = ch[i]; sum += v * v; if abs(v) > peak { peak = abs(v) } }
            let rms = sqrt(sum / Float(frames))
            // грубая оценка доли середины (250–3500 Гц): энергия после вычитания скользящего среднего
            var mid: Float = 0; var prev: Float = 0
            for i in 0..<frames { let hp = ch[i] - prev * 0.92; mid += hp * hp; prev = ch[i] }
            let ratio = rms > 0.001 ? min(1, sqrt(mid / Float(frames)) / rms) : 0
            self.setAmplitude(min(1, rms * 3 + peak * 0.3), mid: ratio)
        }
        applyVolume()
    }

    func setDynamicsParam(_ identifier: String, _ value: Float) {
        guard let tree = dynamics.auAudioUnit.parameterTree else { return }
        for param in tree.allParameters where param.identifier == identifier { param.value = value }
    }

    private func applySpatial() {
        delayNode.bypass = !spatialEnabled
        reverbNode.bypass = !spatialEnabled
    }
    func applyVolume() {
        engine.mainMixerNode.outputVolume = volume
        let g = soundCheckGain(for: current)
        activePlayer.volume = g
    }
    func soundCheckGain(for track: Track?) -> Float {
        guard soundCheckEnabled, let id = track?.id, let g = soundCheckGains[id] else { return 1 }
        return g
    }
    func applyEQ() {
        var gains = (eqPreset == .custom ? manualGains : eqPreset.gains)
        if singEnabled {
            let duck: Float = -14 * (1 - singVoice)
            for i in [3,4,5,6] { gains[i] += duck } // 250, 500, 1k, 2k Гц — полоса вокала, бас и верх сохранены
        }
        for (i, v) in gains.enumerated() where i < 10 { eq.bands[i].gain = v }
    }
    func setManualGain(band: Int, value: Float) {
        guard manualGains.indices.contains(band) else { return }
        if eqPreset != .custom { eqPreset = .custom; manualGains = eqPreset.gains }
        manualGains[band] = value
        applyEQ()
    }

    private func startTimer() {
        timer = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in
            guard let self else { return }
            if self.isPlaying, let started = self.playStartedAt {
                self.currentTime = self.basePosition + Date().timeIntervalSince(started) * TimeInterval(self.playRate)
                if self.duration > 0 {
                    let remaining = self.duration - self.currentTime
                    if remaining <= max(0.35, self.effectiveCrossfade()) && !self.preparingNext && remaining > 0 {
                        self.prepareNextCrossfade()
                    }
                    if remaining <= 0.05 && self.preparedNextToken == nil { self.handleTrackEnd() }
                }
                self.updateNowPlayingThrottled()
            }
        }
        timer?.tolerance = 0.05
    }
    private var lastNowPlayingUpdate = Date.distantPast
    private func updateNowPlayingThrottled() {
        if Date().timeIntervalSince(lastNowPlayingUpdate) > 1 { lastNowPlayingUpdate = Date(); updateNowPlaying() }
    }
    func effectiveCrossfade() -> Double {
        if automixEnabled { return max(crossfadeSeconds, 6) }
        return crossfadeSeconds
    }
    @objc private func handleInterruption(_ note: Notification) {
        guard let info = note.userInfo, let typeRaw = info[AVAudioSessionInterruptionTypeKey] as? UInt,
              let type = AVAudioSession.InterruptionType(rawValue: typeRaw) else { return }
        if type == .began { pauseInternal() }
        if type == .ended { try? AVAudioSession.sharedInstance().setActive(true); if preparedNextToken == nil { /* не авто-возобновляем без жеста — как в iOS */ } }
    }
    @objc private func handleRouteChange(_ note: Notification) {
        try? AVAudioSession.sharedInstance().setActive(true)
    }
}
