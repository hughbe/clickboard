@testable import ClickboardServer
@testable import ClickboardKit
import AVFAudio
import Communicate
import CoreMedia
import Foundation
import Synchronization
import Testing

/// 20 milliseconds at this level, from -1 to 1.
private func piece(_ level: Float) -> Data {
    SoundPacket.samples(count: 960) { _ in (level, level) }
}

@Suite("Sound packets and timing")
struct SoundPacketTests {
    @Test("A packet survives a round trip, and other data isn't a packet")
    func roundTrip() {
        let packet = SoundPacket(number: 70_000, samples: Data([1, 2, 3, 4, 5, 6, 7, 8]))
        #expect(SoundPacket(packet.data) == packet)
        #expect(SoundPacket((Data([0, 0]) + packet.data).dropFirst(2)) == packet)
        for length in [0, 3, 4, 5, 7, 9, 11] { #expect(SoundPacket(packet.data.prefix(length)) == nil) }
    }

    @Test("Samples alternate between the channels and stay in range")
    func converts() {
        let samples = SoundPacket.samples(count: 3) { [(0, 1), (-1, 5), (.nan, -9)][$0] }
        let values = samples.withUnsafeBytes { Array($0.bindMemory(to: Int16.self)) }
        #expect(values == [0, 32_767, -32_767, 32_767, 0, -32_767])
    }

    @Test("Silence passes only for a moment after a sound")
    func silence() {
        var gate = SilenceGate()
        let levels: [Float] = [0, 0.5] + Array(repeating: 0, count: SilenceGate.tail + 1) + [0.5]
        var passed: [Bool] = []
        for level in levels { passed.append(gate.passes(piece(level))) }
        #expect(passed == [false, true] + Array(repeating: true, count: SilenceGate.tail) + [false, true])
    }

    @Test("Playing starts once enough has collected, and again after a gap")
    func starts() {
        var queue = SoundQueue()
        /// Adds 20 milliseconds, and returns whether the queue took it and plays.
        func add() -> [Bool] { [queue.add(0.02), queue.isPlaying] }
        for _ in 0..<4 { #expect(add() == [true, false]) }
        #expect(add() == [true, true])
        for _ in 0..<4 { queue.finish(0.02) }
        #expect(queue.isPlaying)
        queue.finish(0.02)
        #expect(!queue.isPlaying && queue.waiting == 0)
        #expect(add() == [true, false])
    }

    @Test("A silent end is long enough to start playing a very short sound")
    func shortSound() {
        var gate = SilenceGate(), queue = SoundQueue()
        for level in [Float(0.5)] + Array(repeating: 0, count: 30) where gate.passes(piece(level)) { _ = queue.add(0.02) }
        #expect(queue.isPlaying)
    }

    @Test("Sound that collects too much is left out until little is waiting")
    func catchesUp() {
        var queue = SoundQueue()
        var added = 0
        for _ in 0..<50 where queue.add(0.02) { added += 1 }
        #expect(added == 15)
        while queue.waiting > SoundQueue.start + 0.001 {
            let wasAdded = queue.add(0.02)
            #expect(!wasAdded)
            queue.finish(0.02)
        }
        queue.finish(0.02)
        let wasAdded = queue.add(0.02)
        #expect(wasAdded && queue.isPlaying)
    }

    @Test("Captured sound is read with separate and with alternating channels", arguments: [false, true])
    func readsCapture(interleaved: Bool) throws {
        let format = try #require(AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 48_000, channels: 2, interleaved: interleaved))
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 960))
        buffer.frameLength = 960
        for index in 0..<960 {
            let left = Float(index) / 1000, right = -left
            if interleaved {
                buffer.floatChannelData![0][index * 2] = left
                buffer.floatChannelData![0][index * 2 + 1] = right
            } else {
                buffer.floatChannelData![0][index] = left
                buffer.floatChannelData![1][index] = right
            }
        }
        var made: CMSampleBuffer?
        CMAudioSampleBufferCreateWithPacketDescriptions(allocator: nil, dataBuffer: nil, dataReady: false, makeDataReadyCallback: nil, refcon: nil, formatDescription: format.formatDescription, sampleCount: 960, presentationTimeStamp: .zero, packetDescriptions: nil, sampleBufferOut: &made)
        let sample = try #require(made)
        #expect(CMSampleBufferSetDataBufferFromAudioBufferList(sample, blockBufferAllocator: nil, blockBufferMemoryAllocator: nil, flags: 0, bufferList: buffer.audioBufferList) == noErr)
        #expect(ScreenRecorder.samples(in: sample) == SoundPacket.samples(count: 960) { (Float($0) / 1000, -Float($0) / 1000) })
    }
}

@MainActor
@Suite("Playing the Mac's sound")
struct SoundPlayerTests {
    /// An engine that renders into memory when a test asks it to.
    private func quietEngine() throws -> AVAudioEngine {
        let engine = AVAudioEngine()
        try engine.enableManualRenderingMode(.offline, format: #require(AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 2)), maximumFrameCount: 960)
        return engine
    }

    /// The first sample of each channel in the next 20 milliseconds.
    private func render(_ engine: AVAudioEngine) throws -> [Float] {
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: engine.manualRenderingFormat, frameCapacity: 960))
        #expect(try engine.renderOffline(960, to: buffer) == .success)
        return [buffer.floatChannelData![0][480], buffer.floatChannelData![1][480]]
    }

    @Test("It waits for enough sound, plays it in order, and is silent when it runs out")
    func plays() async throws {
        let engine = try quietEngine()
        let player = SoundPlayer(engine: engine)
        func play(_ number: Int) {
            let level = Float(number) / 100
            player.play(SoundPacket(number: UInt32(number), samples: SoundPacket.samples(count: 960) { _ in (level, -level) }))
        }
        for number in 1...4 { play(number) }
        #expect(try render(engine) == [0, 0])
        play(5)
        for number in 1...5 {
            let heard = try render(engine)
            #expect(abs(heard[0] - Float(number) / 100) < 0.001 && abs(heard[1] + Float(number) / 100) < 0.001)
        }
        #expect(try render(engine) == [0, 0])
        await eventually { !player.queue.isPlaying }
        #expect(!player.queue.isPlaying && player.queue.waiting == 0)
        for number in 6...10 { play(number) }
        #expect(abs(try render(engine)[0] - 0.06) < 0.001)
    }

    @Test("After it stops, it starts again without what was waiting")
    func stops() async throws {
        let engine = try quietEngine()
        let player = SoundPlayer(engine: engine)
        for number in 1...8 { player.play(SoundPacket(number: UInt32(number), samples: piece(0.5))) }
        player.stop()
        #expect(!engine.isRunning && player.queue.waiting == 0)
        for number in 9...13 { player.play(SoundPacket(number: UInt32(number), samples: piece(0.2))) }
        // Callbacks for the first packets must not count against the new ones.
        try await Task.sleep(for: .milliseconds(100))
        #expect(abs(player.queue.waiting - 0.1) < 0.001)
        #expect(abs(try render(engine)[0] - 0.2) < 0.001)
    }
}

@MainActor
@Suite("The Mac's sound on the phone", .serialized, .timeLimit(.minutes(1)))
struct SoundTests {
    let host = RecordingHost()
    let server: RemoteServer
    let client: RemoteClient

    init() {
        server = RemoteServer(name: "Test Mac", identity: DeviceIdentity(), host: host, trustedDevices: TrustedDevices(defaults: nil), advertise: false)
        client = RemoteClient(name: "Phone", identity: { [phone = DeviceIdentity()] in phone }, trustedMacs: TrustedDevices(defaults: nil), defaults: nil)
    }

    private func openScreen() async throws -> ScreenStream {
        server.start()
        await eventually { server.listeningPort != nil }
        client.connect(host: "127.0.0.1", port: try #require(server.listeningPort))
        await eventually { client.pairing.request != nil }
        client.pairing.submit(server.pairing.requests.first?.code ?? "")
        await eventually { client.isConnected }
        return try await client.openScreen()
    }

    @Test("Sound arrives in order next to the picture, only when the phone asks for it")
    func arrives() async throws {
        let quiet = PretendDisplay(), loud = PretendDisplay()
        host.onCapture = { [host] _ in
            let withSound = host.soundRequests.last == true
            let display = withSound ? loud : quiet
            return ScreenCapture(displays: [], displayID: 1, frames: display.frames, sound: withSound ? display.sound : nil)
        }
        let viewer = Viewer(try await openScreen())
        var heard: [SoundPacket] = []
        viewer.stream.onSound = { heard.append($0) }
        viewer.stream.show()
        quiet.show(50)
        await eventually { viewer.packets.count == 1 }
        viewer.stream.show(withSound: true)
        await eventually { host.soundRequests == [false, true] && !quiet.isCapturing }
        #expect(server.screenViewers.map(\.hasSound) == [true])
        // More than the phone can leave unconfirmed, so this also checks that it confirms them.
        for number in 1...120 {
            loud.soundContinuation.yield(piece(Float(number) / 200))
            if number.isMultiple(of: 10) {
                loud.show(UInt8(40 + number))
                await eventually { heard.count == number }
            }
        }
        #expect(heard.map(\.number) == Array(1...120))
        #expect(heard.map(\.samples) == (1...120).map { piece(Float($0) / 200) })
        await eventually { viewer.brightness.last.map { abs($0 - 160) <= 3 } == true }
        #expect(abs(try #require(viewer.brightness.last) - 160) <= 3)
        for _ in 0..<40 { loud.soundContinuation.yield(piece(0)) }
        await eventually { heard.count == 120 + SilenceGate.tail }
        try await Task.sleep(for: .milliseconds(200))
        #expect(heard.count == 120 + SilenceGate.tail)
        viewer.stream.close()
        await eventually { !loud.isCapturing }
        #expect(!loud.isCapturing && client.isConnected)
    }

    @Test("Sound is held back and then the capture stops when the phone doesn't answer")
    func stopsWithoutAnswers() async throws {
        let display = PretendDisplay()
        let sent = Mutex(0)
        let sender = ScreenSender(patience: .milliseconds(500)) { message in
            if message.contentType == .audio { sent.withLock { $0 += 1 } }
        }
        var hasEnded = false
        sender.start { ScreenCapture(displays: [], displayID: 1, frames: display.frames, sound: display.sound) } onEnd: { hasEnded = true }
        for _ in 0..<80 { display.soundContinuation.yield(piece(0.5)) }
        await eventually { sent.withLock { $0 } == 50 }
        sender.phoneReceivedSound(20)
        for _ in 0..<80 { display.soundContinuation.yield(piece(0.5)) }
        await eventually { sent.withLock { $0 } == 70 }
        #expect(sent.withLock { $0 } == 70 && !hasEnded)
        await eventually { hasEnded && !display.isCapturing }
        #expect(hasEnded && !display.isCapturing)
    }

    @Test("A still picture is sharpened while sound plays")
    func repeatsFrames() async throws {
        let display = PretendDisplay()
        let sent = Mutex<[Message]>([])
        let sender = ScreenSender { message in sent.withLock { $0.append(message) } }
        sender.start { ScreenCapture(displays: [], displayID: 1, frames: display.frames, sound: display.sound) } onEnd: {}
        display.show(100)
        let start = ContinuousClock.now
        var shown = 0, received = 0
        while shown < 1 + ScreenSender.repeats, ContinuousClock.now - start < .seconds(10) {
            display.soundContinuation.yield(piece(0.5))
            try await Task.sleep(for: .milliseconds(20))
            let (frames, sounds) = sent.withLock { sent in (sent.count { $0.contentType == .data }, sent.count { $0.contentType == .audio }) }
            if frames > shown { shown = frames; sender.phoneShowed(UInt32(frames)) }
            if sounds > received { received = sounds; sender.phoneReceivedSound(UInt32(sounds)) }
        }
        #expect(shown == 1 + ScreenSender.repeats)
        #expect(ContinuousClock.now - start >= .milliseconds(200 * ScreenSender.repeats))
        sender.stop()
    }
}
