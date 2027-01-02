import AVFAudio
import Foundation
import LedgerCore
import UIKit

@MainActor final class HomeFeedback {
    enum Haptic { case light, medium, heavy, success }
    enum Sound: Sendable { case click, tick, delete, undo, success }

    // Reuse generators across a burst of keypad input or a tab scrub.
    private static var impacts: [UIImpactFeedbackGenerator.FeedbackStyle: UIImpactFeedbackGenerator] = [:]
    private static let completion = UINotificationFeedbackGenerator()
    private let audio = AudioEffects()

    static func vibrate(_ haptic: Haptic, settings: Fields) {
        let appearance = LedgerAppearance(settings)
        guard appearance.haptics else { return }
        let style: UIImpactFeedbackGenerator.FeedbackStyle
        switch haptic {
        case .success:
            completion.notificationOccurred(.success)
            return
        case .light: style = appearance.strength >= 3 ? .heavy : (appearance.strength >= 2 ? .medium : .light)
        case .medium: style = appearance.strength >= 2 ? .heavy : .medium
        case .heavy: style = .heavy
        }
        let generator = impacts[style] ?? UIImpactFeedbackGenerator(style: style)
        impacts[style] = generator
        generator.impactOccurred()
        generator.prepare()
    }

    func play(_ sound: Sound, haptic: Haptic?, settings: Fields) {
        if let haptic { Self.vibrate(haptic, settings: settings) }
        guard settings["enableSound"]?.flag != false else { return }
        Task { [audio] in await audio.play(sound) }
    }
}

// Player creation, PCM generation and the audio session's first activation
// must never sit between a UIKit touch and the next display frame.
private actor AudioEffects {
    typealias Sound = HomeFeedback.Sound
    private var players: [Sound: AVAudioPlayer] = [:]

    func play(_ sound: Sound) {
        if players[sound] == nil { players[sound] = try? AVAudioPlayer(data: waveform(sound)) }
        players[sound]?.currentTime = 0
        players[sound]?.play()
    }

    // The five short UI effects in services/feedback.ts, rendered as mono PCM.
    private func waveform(_ sound: Sound) -> Data {
        let start: Double
        let end: Double
        let length: Double
        let volume: Double
        let fade: Double
        switch sound {
        case .click: (start, end, length, volume, fade) = (800, 400, 0.05, 0.3, 0.05)
        case .tick: (start, end, length, volume, fade) = (600, 300, 0.03, 0.1, 0.03)
        case .delete: (start, end, length, volume, fade) = (150, 100, 0.08, 0.4, 0.08)
        case .undo: (start, end, length, volume, fade) = (200, 400, 0.15, 0.2, 0.15)
        case .success: (start, end, length, volume, fade) = (400, 800, 0.2, 0.2, 0.1)
        }
        let rate = 44100
        let count = Int(length * Double(rate))
        var bytes = Data()
        func number<T: FixedWidthInteger>(_ value: T) {
            withUnsafeBytes(of: value.littleEndian) { bytes.append(contentsOf: $0) }
        }
        bytes.append(contentsOf: "RIFF".utf8)
        number(UInt32(36 + count * 2))
        bytes.append(contentsOf: "WAVEfmt ".utf8)
        number(UInt32(16))
        number(UInt16(1))
        number(UInt16(1))
        number(UInt32(rate))
        number(UInt32(rate * 2))
        number(UInt16(2))
        number(UInt16(16))
        bytes.append(contentsOf: "data".utf8)
        number(UInt32(count * 2))
        var phase = 0.0
        for i in 0..<count {
            let t = Double(i) / Double(rate)
            let p = min(1, t / fade)
            let frequency = sound == .delete ? start + (end - start) * p : start * pow(end / start, p)
            let linear = sound == .success || sound == .undo
            let gain = linear ? volume * (1 - t / length) : volume * pow(0.01 / volume, p)
            let wave = sound == .delete ? 2 / Double.pi * asin(sin(phase)) : sin(phase)
            number(Int16(wave * gain * 32767))
            phase += 2 * Double.pi * frequency / Double(rate)
        }
        return bytes
    }
}
