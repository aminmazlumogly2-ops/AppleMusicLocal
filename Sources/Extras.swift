import Foundation
import SwiftUI
import Translation
import UIKit
import CoreHaptics

// MARK: - Офлайн-перевод текста (Translation framework, на устройстве)

enum LyricsTranslator {
    /// Произношение: японский — транскрипция латиницей через CFStringTokenizer
    /// (kCFStringTokenizerTransformLatinTranscription обрабатывает кандзи в ромадзи),
    /// остальные письменности — CFStringTransform toLatin.
    static func transliterate(_ text: String) -> String {
        // Разбиваем по токенам CFStringTokenizer и транслитерируем каждый в латиницу.
        let nsText = text as NSString
        let tokenizer = CFStringTokenizerCreate(nil, text as CFString, CFRange(location: 0, length: nsText.length),
                                                  CFStringTokenizerTokenType(rawValue: UInt(kCFStringTokenizerUnitLineBreak)), Locale(identifier: "en") as CFLocale)
        var out = ""
        while CFStringTokenizerAdvanceToNextToken(tokenizer) != CFStringTokenizerTokenType.none {
            let r = CFStringTokenizerGetCurrentTokenRange(tokenizer)
            let token = nsText.substring(with: r)
            let t = token.applyingTransform(StringTransform.toLatin, reverse: false) ?? token
            out += t
        }
        if out.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { out = text }
        return out
    }

    /// Пакетный офлайн-перевод с clientIdentifier. Возвращает nil, если язык недоступен/отменено — UI оставляет оригинал.
    static func translateLines(_ lines: [String], target: Locale = Locale(identifier: "ru")) async -> [String]? {
        let sample = lines.first { !$0.trimmingCharacters(in: .whitespaces).isEmpty } ?? ""
        guard !sample.isEmpty else { return lines }
        // Источник определяем по скрипту первой строки
        let source = detectSource(sample)
        guard #available(iOS 26.0, *) else { return nil } // installedSource-init только iOS 26+; ниже перевод недоступен, UI оставит оригинал
        let session = TranslationSession(installedSource: source.language, target: target.language)
        // Предзагрузка языковой пары (на физическом iPhone скачивает модель офлайн)
        try? await session.prepareTranslation()
        let requests = lines.enumerated().map { i, s in
            TranslationSession.Request(sourceText: s, clientIdentifier: "\(i)")
        }
        var results = [String](repeating: "", count: lines.count)
        do {
            for try await response in session.translate(batch: requests) {
                guard let id = response.clientIdentifier, let idx = Int(id), lines.indices.contains(idx) else { continue }
                results[idx] = response.targetText
            }
        } catch {
            return nil
        }
        return results.map { $0.isEmpty ? "" : $0 }
    }

    private static func detectSource(_ s: String) -> Locale {
        for scalar in s.unicodeScalars {
            let v = scalar.value
            if (0x3040...0x30FF).contains(v) || (0x4E00...0x9FFF).contains(v) { return Locale(identifier: "ja") }
            if (0xAC00...0xD7AF).contains(v) { return Locale(identifier: "ko") }
            if (0x0400...0x04FF).contains(v) { return Locale(identifier: "ru") }
            if (0x0600...0x06FF).contains(v) { return Locale(identifier: "ar") }
        }
        return Locale(identifier: "en")
    }
}

// MARK: - Music Haptics (CoreHaptics по амплитуде живого буфера)

final class HapticsEngine: ObservableObject, @unchecked Sendable {
    static let shared = HapticsEngine()
    @Published var enabled = false { didSet { enabled ? start() : stop() } }
    @Published var modeVocalsOnly = false
    @Published var intensity: Double = 0.66 // Слабая/Средняя/Сильная
    private var engine: CHHapticEngine?
    private var player: CHHapticAdvancedPatternPlayer?
    private var timer: Timer?
    private var observerAdded = false

    private func ensureEngine() -> CHHapticEngine? {
        if let engine { return engine }
        guard CHHapticEngine.capabilitiesForHardware().supportsHaptics else { return nil }
        let e = try? CHHapticEngine()
        e?.playsHapticsOnly = true
        e?.resetHandler = { [weak self] in try? self?.engine?.start(); self?.restartPlayer() }
        engine = e
        return e
    }

    func start() {
        guard let e = ensureEngine() else { return }
        do {
            try e.start()
            restartPlayer()
            if !observerAdded {
                NotificationCenter.default.addObserver(self, selector: #selector(resumeOnForeground), name: UIApplication.willEnterForegroundNotification, object: nil)
                observerAdded = true
            }
            timer?.invalidate()
            timer = Timer.scheduledTimer(withTimeInterval: 0.15, repeats: true) { [weak self] _ in self?.tick() }
            timer?.tolerance = 0.03
        } catch { }
    }

    private func restartPlayer() {
        guard let e = engine else { return }
        try? player?.cancel()
        let event = CHHapticEvent(eventType: .hapticContinuous,
                                  parameters: [
                                    CHHapticEventParameter(parameterID: .hapticIntensity, value: 0.3),
                                    CHHapticEventParameter(parameterID: .hapticSharpness, value: modeVocalsOnly ? 0.25 : 0.6)],
                                  relativeTime: 0, duration: 120)
        guard let pattern = try? CHHapticPattern(events: [event], parameters: []),
              let p = try? e.makeAdvancedPlayer(with: pattern) else { return }
        player = p
        try? p.start(atTime: CHHapticTimeImmediate)
    }

    private func tick() {
        guard enabled, let p = player else { return }
        let level = AudioEngine.shared.amplitudeLevel
        // Режим «Только вокал»: реагируем преимущественно на середину спектра
        let energy = modeVocalsOnly ? level.amp * (0.35 + level.mid) : level.amp
        let scaled = Float(min(1.0, max(0.03, Double(energy) * intensity * 1.6)))
        let sharp: Float = modeVocalsOnly ? 0.2 + level.mid * 0.3 : 0.5 + level.mid * 0.4
        p.sendParameters([
            CHHapticDynamicParameter(parameterID: .hapticIntensityControl, value: scaled, relativeTime: 0),
            CHHapticDynamicParameter(parameterID: .hapticSharpnessControl, value: min(1, sharp), relativeTime: 0)
        ], atTime: CHHapticTimeImmediate)
    }

    @objc private func resumeOnForeground() {
        guard enabled else { return }
        try? engine?.start()
        try? player?.start(atTime: CHHapticTimeImmediate)
    }

    func stop() {
        timer?.invalidate(); timer = nil
        try? player?.cancel()
        player = nil
        if observerAdded {
            NotificationCenter.default.removeObserver(self, name: UIApplication.willEnterForegroundNotification, object: nil)
            observerAdded = false
        }
    }
}
