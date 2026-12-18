import AVFoundation

/// Memutar PCM dari JitterBuffer lewat AVAudioEngine + AVAudioPlayerNode.
/// Feeder thread menjaga ±`maxPending` buffer (≈ 20 ms) terjadwal di player node.
final class AudioPlayer {
    private let engine = AVAudioEngine()
    private let node = AVAudioPlayerNode()
    private let format: AVAudioFormat
    private let jitter: JitterBuffer
    private let feeder = DispatchQueue(label: "dac.feeder", qos: .userInteractive)

    private let lock = NSLock()
    private var running = false
    private var generation = 0
    private var pending = 0
    private let maxPending = 3
    private var lastFrames = 320
    private var observers: [NSObjectProtocol] = []

    init(jitter: JitterBuffer) {
        self.jitter = jitter
        format = AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 2)!
        engine.attach(node)
        engine.connect(node, to: engine.mainMixerNode, format: format)
    }

    func start() throws {
        let session = AVAudioSession.sharedInstance()
        try session.setCategory(.playback, mode: .default, options: [])
        try session.setPreferredSampleRate(48_000)
        try session.setPreferredIOBufferDuration(0.01)
        try session.setActive(true)

        lock.lock(); pending = 0; running = true; generation += 1; let gen = generation; lock.unlock()
        try engine.start()
        node.play()
        addObservers()
        feeder.async { [weak self] in self?.feedLoop(gen) }
    }

    func stop() {
        lock.lock(); running = false; generation += 1; lock.unlock()
        removeObservers()
        node.stop()
        engine.stop()
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    // MARK: feeder
    private func feedLoop(_ gen: Int) {
        while isCurrent(gen) {
            fill: while pendingCount() < maxPending {
                switch jitter.pop() {
                case .packet(let d): schedule(d)
                case .lost:          scheduleSilence(frames: lastFrames)
                case .notReady:      break fill
                }
            }
            usleep(2_000)
        }
    }

    private func isCurrent(_ gen: Int) -> Bool { lock.lock(); defer { lock.unlock() }; return running && generation == gen }
    private func pendingCount() -> Int { lock.lock(); defer { lock.unlock() }; return pending }
    private func adjustPending(_ d: Int) { lock.lock(); pending = max(0, pending + d); lock.unlock() }

    private func schedule(_ data: Data) {
        let frames = data.count / 4
        guard frames > 0,
              let buf = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames)),
              let ch = buf.floatChannelData else { return }
        buf.frameLength = AVAudioFrameCount(frames)
        lastFrames = frames
        let l = ch[0], r = ch[1]
        let scale: Float = 1.0 / 32768.0
        data.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
            for i in 0..<frames {                 // PCM16 little-endian interleaved -> Float32 planar
                let o = i * 4
                let sl = Int16(bitPattern: UInt16(raw[o]) | (UInt16(raw[o + 1]) << 8))
                let sr = Int16(bitPattern: UInt16(raw[o + 2]) | (UInt16(raw[o + 3]) << 8))
                l[i] = Float(sl) * scale
                r[i] = Float(sr) * scale
            }
        }
        enqueue(buf)
    }

    private func scheduleSilence(frames: Int) {
        guard let buf = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames)),
              let ch = buf.floatChannelData else { return }
        buf.frameLength = AVAudioFrameCount(frames)
        memset(ch[0], 0, frames * MemoryLayout<Float>.size)
        memset(ch[1], 0, frames * MemoryLayout<Float>.size)
        enqueue(buf)
    }

    private func enqueue(_ buf: AVAudioPCMBuffer) {
        adjustPending(1)
        node.scheduleBuffer(buf, completionHandler: { [weak self] in self?.adjustPending(-1) })
    }

    // MARK: interruption / route
    private func addObservers() {
        let nc = NotificationCenter.default
        observers.append(nc.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) { [weak self] n in
            guard let t = n.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
                  AVAudioSession.InterruptionType(rawValue: t) == .ended else { return }
            self?.recover()
        })
        observers.append(nc.addObserver(forName: .AVAudioEngineConfigurationChange, object: engine, queue: .main) { [weak self] _ in
            self?.recover()
        })
    }
    private func removeObservers() {
        observers.forEach { NotificationCenter.default.removeObserver($0) }
        observers.removeAll()
    }
    private func recover() {
        guard isCurrent(generation) else { return }
        try? AVAudioSession.sharedInstance().setActive(true)
        lock.lock(); pending = 0; lock.unlock()
        if !engine.isRunning { try? engine.start() }
        node.play()
    }
}
