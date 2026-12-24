import Foundation
import AVFoundation
import NovaSwiftKit

/// SFX and music buses feed the main mixer (master volume). SFX use the original's voice list (0x004d6550):
/// 16 virtual voices, first 8 audible; the rest run at zero volume so they can surface mid-sample (0x004d6b90).
final class GameAudioEngine {
    /// 22.05 kHz mono is EV Nova's mixing rate.
    static let canonicalRate: Double = 22050
    static let canonicalFormat = AVAudioFormat(standardFormatWithSampleRate: canonicalRate, channels: 1)!

    private let engine = AVAudioEngine()
    private let sfxBus = AVAudioMixerNode()
    private let musicBus = AVAudioMixerNode()

    private var voices: [AVAudioPlayerNode] = []
    struct VoiceRef { var node: Int; var endTime: TimeInterval; var gain: Float }
    private var voiceList = OriginalAudio.VoiceList<VoiceRef>()
    private var freeNodes: [Int] = []
    private let musicPlayer = AVAudioPlayerNode()

    private var loopVoices: [String: AVAudioPlayerNode] = [:]
    /// Pre-attached and recycled: attaching a node to a running `AVAudioEngine` causes an audible hitch.
    private var loopPool: [AVAudioPlayerNode] = []

    private var started = false
    private var musicURL: URL?
    private var musicWasPlayingBeforePause = false

    init(voiceCount: Int = OriginalAudio.slotCount) {
        engine.attach(sfxBus)
        engine.attach(musicBus)
        engine.connect(sfxBus, to: engine.mainMixerNode, format: Self.canonicalFormat)
        engine.connect(musicBus, to: engine.mainMixerNode, format: nil)

        for _ in 0..<voiceCount {
            let v = AVAudioPlayerNode()
            engine.attach(v)
            engine.connect(v, to: sfxBus, format: Self.canonicalFormat)
            voices.append(v)
        }
        freeNodes = Array(voices.indices.reversed())
        for _ in 0..<8 {
            let v = AVAudioPlayerNode()
            engine.attach(v)
            engine.connect(v, to: sfxBus, format: Self.canonicalFormat)
            loopPool.append(v)
        }
        engine.attach(musicPlayer)
    }


    func start() {
        guard !started else { return }
        #if os(iOS)
        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.ambient, options: [.mixWithOthers])
        try? session.setActive(true)
        #endif
        engine.prepare()
        do {
            try engine.start()
            started = true
            Log.audio.debug("engine started: outputVolume=\(self.engine.mainMixerNode.outputVolume, privacy: .public) isRunning=\(self.engine.isRunning, privacy: .public)")
        }
        catch {
            Log.audio.error("engine failed to start: \(error, privacy: .public)")
        }
    }

    func stop() {
        guard started else { return }
        musicPlayer.stop()
        voices.forEach { $0.stop() }
        voiceList = OriginalAudio.VoiceList<VoiceRef>()
        freeNodes = Array(voices.indices.reversed())
        for (_, voice) in loopVoices { voice.stop(); loopPool.append(voice) }
        loopVoices.removeAll()
        engine.stop()
        started = false
        #if os(iOS)
        try? AVAudioSession.sharedInstance().setActive(false)
        #endif
    }

    /// One-shot voices keep running so menu beeps still sound.
    func setSustainedAudioPaused(_ paused: Bool) {
        guard started else { return }
        if paused {
            if musicPlayer.isPlaying {
                musicPlayer.pause()
                musicWasPlayingBeforePause = true
            }
            for (_, voice) in loopVoices where voice.isPlaying { voice.pause() }
        } else {
            if musicWasPlayingBeforePause {
                musicPlayer.play()
                musicWasPlayingBeforePause = false
            }
            for (_, voice) in loopVoices { voice.play() }
        }
    }


    var masterVolume: Float {
        get { engine.mainMixerNode.outputVolume }
        set { engine.mainMixerNode.outputVolume = newValue }
    }
    var sfxVolume: Float {
        get { sfxBus.outputVolume }
        set { sfxBus.outputVolume = newValue }
    }
    var musicVolume: Float {
        get { musicBus.outputVolume }
        set { musicBus.outputVolume = newValue }
    }


    private static func now() -> TimeInterval { ProcessInfo.processInfo.systemUptime }

    /// Voices free at sample end (0x004d6b90).
    private func purgeFinished() {
        let t = Self.now()
        for gone in voiceList.remove(where: { $0.payload.endTime <= t }) where gone.payload.node >= 0 {
            freeNodes.append(gone.payload.node)
        }
    }

    private func relevel() {
        for (i, v) in voiceList.voices.enumerated() where v.payload.node >= 0 {
            let node = voices[v.payload.node]
            node.volume = OriginalAudio.VoiceList<VoiceRef>.isAudible(index: i) ? v.payload.gain : 0
            node.pan = 0
        }
    }

    /// `volume`: 128 = unity. Returns false if dropped (ranked below all 16 voices).
    @discardableResult
    func play(_ buffer: AVAudioPCMBuffer, soundID: Int, priority: Int, volume: Int,
              gainScale: Float = 1) -> Bool {
        if !started { start() }
        guard started else { return false }
        purgeFinished()
        let duration = Double(buffer.frameLength) / buffer.format.sampleRate
        let clamped = min(max(volume, 0), OriginalAudio.unityVolume)
        let gain = Float(clamped) / Float(OriginalAudio.unityVolume) * gainScale
        let ref = VoiceRef(node: -1, endTime: Self.now() + duration, gain: gain)
        switch voiceList.insert(soundID: soundID, priority: priority, volume: volume, payload: ref) {
        case .dropped:
            return false
        case let .inserted(index, evicted):
            let node: Int
            if let evicted, evicted.payload.node >= 0 {
                node = evicted.payload.node
            } else if let free = freeNodes.popLast() {
                node = free
            } else {
                voiceList.remove(where: { $0.payload.node < 0 })
                return false
            }
            var bound = ref
            bound.node = node
            voiceList.setPayload(at: index, bound)
            let voice = voices[node]
            voice.volume = 0
            // `.interrupts` replaces the node's buffer without the blocking `stop()`.
            voice.scheduleBuffer(buffer, at: nil, options: [.interrupts], completionHandler: nil)
            if !voice.isPlaying { voice.play() }
            relevel()
            return true
        }
    }

    /// 0x004d6770. soundID 0 = every voice.
    func activeCount(soundID: Int) -> Int {
        purgeFinished()
        return voiceList.count(soundID: soundID)
    }

    func isPlaying(soundID: Int) -> Bool { activeCount(soundID: soundID) > 0 }

    /// 0x004d67d0. soundID 0 = all.
    func stop(soundID: Int) {
        let gone = voiceList.remove(where: { soundID == 0 || $0.soundID == soundID })
        for v in gone where v.payload.node >= 0 {
            voices[v.payload.node].volume = 0
            freeNodes.append(v.payload.node)
        }
        relevel()
    }


    func playLoop(id: String, buffer: AVAudioPCMBuffer, volume: Float = 1, pan: Float = 0) {
        if !started { start() }
        guard started else { return }
        if let existing = loopVoices[id] {
            existing.volume = max(0, min(1, volume))
            existing.pan = max(-1, min(1, pan))
            return
        }
        guard let voice = loopPool.popLast() else { return }
        voice.volume = max(0, min(1, volume))
        voice.pan = max(-1, min(1, pan))
        voice.scheduleBuffer(buffer, at: nil, options: [.loops], completionHandler: nil)
        voice.play()
        loopVoices[id] = voice
    }

    func updateLoop(id: String, volume: Float, pan: Float) {
        guard let voice = loopVoices[id] else { return }
        voice.volume = max(0, min(1, volume))
        voice.pan = max(-1, min(1, pan))
    }

    func stopLoop(id: String) {
        guard let voice = loopVoices.removeValue(forKey: id) else { return }
        voice.stop()
        loopPool.append(voice)
    }

    func stopAllLoops() {
        for (_, voice) in loopVoices { voice.stop(); loopPool.append(voice) }
        loopVoices.removeAll()
    }


    /// Bumped on start/stop so stale fades don't touch the current track.
    private var musicGeneration = 0

    /// As `FUN_004ab5d0`: re-levels to `playingGain` after 40 ticks (0x004ab8d0). Plays once.
    func startMusic(url: URL, startGain: Float, playingGain: Float) {
        if !started { start() }
        guard started else {
            Log.audio.error("startMusic: engine not started, cannot play \(url.lastPathComponent, privacy: .public)")
            return
        }
        HangWatchdog.note("startMusic \(url.lastPathComponent)")
        let file: AVAudioFile
        do {
            file = try AVAudioFile(forReading: url)
        } catch {
            Log.audio.error("startMusic: cannot open \(url.path, privacy: .public): \(error, privacy: .public)")
            return
        }
        musicGeneration += 1
        let generation = musicGeneration
        musicURL = url
        musicPlayer.stop()
        engine.disconnectNodeOutput(musicPlayer)
        engine.connect(musicPlayer, to: musicBus, format: file.processingFormat)
        musicPlayer.volume = startGain
        musicPlayer.scheduleFile(file, at: nil) { [weak self] in
            DispatchQueue.main.async {
                guard let self, self.musicGeneration == generation else { return }
                self.musicURL = nil
            }
        }
        musicPlayer.play()
        let service = Double(OriginalAudio.musicServiceTicks) / 60
        DispatchQueue.main.asyncAfter(deadline: .now() + service) { [weak self] in
            guard let self, self.musicGeneration == generation, self.musicPlayer.isPlaying else { return }
            self.musicPlayer.volume = playingGain
        }
        Log.audio.debug("startMusic: playing \(url.lastPathComponent, privacy: .public) once at \(startGain, privacy: .public)")
    }

    func setMusicGain(_ gain: Float) {
        guard musicURL != nil else { return }
        musicPlayer.volume = gain
    }

    /// `FUN_004ab820`: down 8/256 per 60 Hz tick, then stop.
    func fadeOutMusic() {
        guard musicURL != nil, musicPlayer.isPlaying else { stopMusic(); return }
        musicGeneration += 1
        let generation = musicGeneration
        let step: Float = 8.0 / 256.0
        func tick() {
            guard musicGeneration == generation else { return }
            let next = musicPlayer.volume - step
            if next <= 0 { stopMusic(); return }
            musicPlayer.volume = next
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.0 / 60) { tick() }
        }
        tick()
    }

    func stopMusic() {
        musicGeneration += 1
        musicURL = nil
        musicPlayer.stop()
    }

    var isMusicPlaying: Bool { musicURL != nil && musicPlayer.isPlaying }
}
