import Foundation
import AVFoundation
import NovaSwiftKit

final class NovaSoundLibrary {
    private var game: NovaGame?
    private var cache: [Int: AVAudioPCMBuffer?] = [:]   // nil entry = known-undecodable
    private var ratedCache: [String: AVAudioPCMBuffer] = [:]
    var loadedGame: NovaGame? { game }

    func attach(game: NovaGame?) {
        self.game = game
        cache.removeAll()
        ratedCache.removeAll()
    }

    func buffer(for id: Int, rate: Double) -> AVAudioPCMBuffer? {
        guard rate > 0, abs(rate - 1) > 1e-6 else { return buffer(for: id) }
        let key = "\(id)@\(rate)"
        if let hit = ratedCache[key] { return hit }
        guard let built = decodeBuffer(id, rate: rate) else { return nil }
        ratedCache[key] = built
        return built
    }

    func availableIDs() -> [Int] { game?.soundIDs() ?? [] }
    func name(for id: Int) -> String? { game?.soundName(id) }

    func buffer(for id: Int) -> AVAudioPCMBuffer? {
        if let cached = cache[id] { return cached }
        let built = decodeBuffer(id)
        cache[id] = built            // cache the miss too, so we don't retry decoding
        return built
    }

    private func decodeBuffer(_ id: Int, rate: Double = 1) -> AVAudioPCMBuffer? {
        guard let sound = game?.sound(id), !sound.samples.isEmpty else { return nil }
        let src = sound.samples
        let srcRate = (sound.sampleRate > 0 ? sound.sampleRate : GameAudioEngine.canonicalRate) * rate
        let dstRate = GameAudioEngine.canonicalRate

        let out: [Float]
        if abs(srcRate - dstRate) < 1 {
            out = src
        } else {
            out = Self.resampleLinear(src, from: srcRate, to: dstRate)
        }
        guard !out.isEmpty,
              let buffer = AVAudioPCMBuffer(pcmFormat: GameAudioEngine.canonicalFormat,
                                            frameCapacity: AVAudioFrameCount(out.count)),
              let channel = buffer.floatChannelData?[0] else { return nil }
        out.withUnsafeBufferPointer { channel.update(from: $0.baseAddress!, count: out.count) }
        buffer.frameLength = AVAudioFrameCount(out.count)
        return buffer
    }

    static func resampleLinear(_ input: [Float], from srcRate: Double, to dstRate: Double) -> [Float] {
        guard srcRate > 0, dstRate > 0, input.count > 1 else { return input }
        let ratio = srcRate / dstRate
        let outCount = Int(Double(input.count) / ratio)
        guard outCount > 0 else { return input }
        var out = [Float](repeating: 0, count: outCount)
        for i in 0..<outCount {
            let pos = Double(i) * ratio
            let i0 = Int(pos)
            let frac = Float(pos - Double(i0))
            let a = input[i0]
            let b = i0 + 1 < input.count ? input[i0 + 1] : a
            out[i] = a + (b - a) * frac
        }
        return out
    }
}
