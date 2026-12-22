import AVFAudio

/// Plays the Mac's sound.
@MainActor
public final class SoundPlayer {
    private let engine: AVAudioEngine
    private let node = AVAudioPlayerNode()
    private let format = AVAudioFormat(standardFormatWithSampleRate: SoundPacket.sampleRate, channels: AVAudioChannelCount(SoundPacket.channels))!
    private(set) var queue = SoundQueue()
    /// Counts calls to ``stop()``, so that sound from before one isn't subtracted from what came after.
    private var run = 0
    private var observer: (any NSObjectProtocol)?
    /// When to try again after the engine couldn't start, for example during a phone call.
    private var nextStart = ContinuousClock.now

    /// - Parameter engine: What plays the sound. Tests pass one that doesn't use the speakers.
    public init(engine: AVAudioEngine = AVAudioEngine()) {
        self.engine = engine
        engine.attach(node)
        engine.connect(node, to: engine.mainMixerNode, format: format)
        // The engine stops when the output changes, for example to headphones. The next packet starts
        // it again.
        observer = NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange, object: engine, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.stop() }
        }
    }

    isolated deinit {
        if let observer { NotificationCenter.default.removeObserver(observer) }
        engine.stop()
    }

    /// Plays a packet after the ones before it.
    public func play(_ packet: SoundPacket) {
        let count = packet.samples.count / SoundPacket.bytesPerFrame
        let duration = Double(count) / SoundPacket.sampleRate
        guard let buffer = buffer(packet.samples, count: count) else { return }
        if !engine.isRunning {
            guard ContinuousClock.now >= nextStart else { return }
            #if os(iOS)
            guard isSessionActive else {
                activateSession()
                return
            }
            #endif
            reset()
            do {
                try engine.start()
            } catch {
                #if os(iOS)
                isSessionActive = false
                #endif
                nextStart = .now + .seconds(1)
                return
            }
        }
        guard queue.add(duration) else { return }
        node.scheduleBuffer(buffer, completionCallbackType: .dataConsumed) { [weak self, run] _ in
            Task { @MainActor in self?.finish(duration, run: run) }
        }
        if queue.isPlaying, !node.isPlaying { node.play() }
    }

    /// Stops at once and forgets what hasn't been played.
    public func stop() {
        reset()
        engine.stop()
    }

    /// Stops, and lets another app continue with the sound that this one interrupted.
    public func finish() {
        stop()
        #if os(iOS)
        guard isSessionActive || isActivating else { return }
        isSessionActive = false
        Self.sessionQueue.async {
            try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        }
        #endif
    }

    #if os(iOS)
    /// Changing the session can take a while, so it must not happen on the main thread. The queue keeps
    /// the changes in order.
    private static let sessionQueue = DispatchQueue(label: "Clickboard audio session", qos: .userInitiated)
    private var isSessionActive = false
    private var isActivating = false

    /// Asks the system to let this app play. Sound that arrives in the meantime is left out.
    private func activateSession() {
        guard !isActivating else { return }
        isActivating = true
        Task {
            let isActive = await withCheckedContinuation { continuation in
                Self.sessionQueue.async {
                    let session = AVAudioSession.sharedInstance()
                    do {
                        // The user turned the sound on, so it plays in silent mode too.
                        try session.setCategory(.playback)
                        try session.setActive(true)
                        continuation.resume(returning: true)
                    } catch {
                        continuation.resume(returning: false)
                    }
                }
            }
            isActivating = false
            isSessionActive = isActive
            if !isActive { nextStart = .now + .seconds(1) }
        }
    }
    #endif

    private func reset() {
        run += 1
        queue = SoundQueue()
        node.stop()
    }

    private func finish(_ duration: Double, run: Int) {
        guard run == self.run else { return }
        queue.finish(duration)
        if !queue.isPlaying { node.pause() }
    }

    private func buffer(_ samples: Data, count: Int) -> AVAudioPCMBuffer? {
        guard count > 0, let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(count)), let channels = buffer.floatChannelData else { return nil }
        buffer.frameLength = AVAudioFrameCount(count)
        samples.withUnsafeBytes { bytes in
            for index in 0..<count * SoundPacket.channels {
                let sample = Int16(littleEndian: bytes.loadUnaligned(fromByteOffset: index * 2, as: Int16.self))
                channels[index % SoundPacket.channels][index / SoundPacket.channels] = Float(sample) / 32_767
            }
        }
        return buffer
    }
}
