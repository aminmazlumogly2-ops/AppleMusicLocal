import Foundation
import AVFoundation

extension AudioEngine {
    func loadPersistedAnalysis() {
        if let d = UserDefaults.standard.dictionary(forKey: "musicapp.soundcheck") as? [String: Double] {
            soundCheckGains = d.mapValues { Float($0) }
        }
        if let d = UserDefaults.standard.dictionary(forKey: "musicapp.bpm") as? [String: Double] {
            bpmCache = d
        }
        applyEQ()
    }
    func persistAnalysis() {
        UserDefaults.standard.set(soundCheckGains.mapValues { Double($0) }, forKey: "musicapp.soundcheck")
        UserDefaults.standard.set(bpmCache, forKey: "musicapp.bpm")
    }

    func analyzeAsync(url: URL, trackID: String) {
        if soundCheckGains[trackID] != nil && bpmCache[trackID] != nil { return }
        Task.detached(priority: .utility) { [weak self] in
            guard let self else { return }
            let result = Self.analyzeFile(url: url)
            await MainActor.run {
                if let g = result.gain { self.soundCheckGains[trackID] = g }
                if let b = result.bpm { self.bpmCache[trackID] = b }
                self.persistAnalysis()
                if self.current?.id == trackID { self.applyVolume() }
            }
        }
    }

    /// Sound Check (RMS-цель −14 LUFS) + оценка BPM автокорреляцией огибающей онсетов.
    static func analyzeFile(url: URL) -> (gain: Float?, bpm: Double?) {
        guard let file = try? AVAudioFile(forReading: url) else { return (nil, nil) }
        let sr = file.fileFormat.sampleRate
        let channels = max(1, Int(file.fileFormat.channelCount))
        let totalFrames = Int(file.length)
        let maxFrames = Int(sr * 60)
        let framesToRead = min(totalFrames, maxFrames)
        guard framesToRead > Int(sr) else { return (nil, nil) }
        guard let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(framesToRead)) else { return (nil, nil) }
        file.framePosition = 0
        do { try file.read(into: buffer) } catch { return (nil, nil) }
        guard let data = buffer.floatChannelData else { return (nil, nil) }
        let frames = Int(buffer.frameLength)
        var sumSq: Double = 0
        var mono = [Float](repeating: 0, count: frames)
        for ch in 0..<channels {
            let ptr = data[ch]
            for i in 0..<frames { mono[i] += ptr[i] / Float(channels) }
        }
        for v in mono { sumSq += Double(v) * Double(v) }
        let rms = sqrt(sumSq / Double(frames))
        var gain: Float? = nil
        if rms > 0.0005 {
            let loudnessDB = 20 * log10(rms)
            let target = -14.0
            let g = pow(10.0, (target - loudnessDB) / 20.0)
            gain = Float(min(1.8, max(0.45, g)))
        }
        // BPM: огибающая онсетов 100 Гц, автокорреляция лагов 0.33–1.0 с (60–180 BPM)
        let envRate = 100.0
        let hop = Int(sr / envRate)
        var env: [Float] = []
        env.reserveCapacity(frames / hop)
        var prevEnergy: Float = 0
        var i = 0
        while i + hop <= frames {
            var e: Float = 0
            for j in 0..<hop { let v = mono[i + j]; e += v * v }
            e = sqrt(e / Float(hop))
            let onset = max(0, e - prevEnergy)
            env.append(onset)
            prevEnergy = e
            i += hop
        }
        var bpm: Double? = nil
        if env.count > 200 {
            // сглаживание
            var smooth = env
            for k in 1..<env.count { smooth[k] = env[k] * 0.5 + env[k - 1] * 0.5 }
            let mean = smooth.reduce(0, +) / Float(smooth.count)
            for k in 0..<smooth.count { smooth[k] -= mean }
            let minLag = Int(envRate * 60.0 / 180.0)
            let maxLag = Int(envRate * 60.0 / 60.0)
            var bestLag = 0; var bestVal: Float = -1
            for lag in minLag...min(maxLag, smooth.count - 1) {
                var corr: Float = 0
                let n = smooth.count - lag
                for k in 0..<n { corr += smooth[k] * smooth[k + lag] }
                if corr > bestVal { bestVal = corr; bestLag = lag }
            }
            if bestLag > 0 { bpm = 60.0 / (Double(bestLag) / envRate) }
        }
        return (gain, bpm)
    }
}
