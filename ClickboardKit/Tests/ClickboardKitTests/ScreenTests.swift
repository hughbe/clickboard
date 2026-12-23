@testable import ClickboardServer
@testable import ClickboardKit
import Communicate
import CoreMedia
import CoreVideo
import Foundation
import Synchronization
import Testing
import VideoToolbox

@Suite("Video packets and layout")
struct VideoPacketTests {
    private let packet = VideoPacket(number: 70_000, isKeyframe: true, pointer: CGPoint(x: 0.25, y: 1), parameterSets: [Data([1, 2]), Data(repeating: 7, count: 300)], frame: Data([9, 8, 7]))

    @Test("A packet survives a round trip")
    func roundTrip() {
        #expect(VideoPacket(packet.data) == packet)
        let plain = VideoPacket(number: 2, isKeyframe: false, pointer: nil, parameterSets: [], frame: Data([1]))
        #expect(VideoPacket(plain.data) == plain)
        // A slice doesn't start at index 0.
        #expect(VideoPacket((Data([0, 0]) + packet.data).dropFirst(2)) == packet)
    }

    @Test("Data that was cut short isn't a packet")
    func cutShort() {
        let header = packet.data.count - packet.frame.count
        for length in 0...header { #expect(VideoPacket(packet.data.prefix(length)) == nil) }
    }

    @Test("Nothing can be shown before a complete keyframe")
    func needsKeyframe() {
        var unpacker = VideoUnpacker()
        #expect(unpacker.sampleBuffer(for: VideoPacket(number: 1, isKeyframe: false, pointer: nil, parameterSets: [], frame: Data([1]))) == nil)
        #expect(unpacker.sampleBuffer(for: packet) == nil)
        #expect(unpacker.size == nil)
    }

    @Test("The picture fits in the view, and follows the pointer when it is zoomed in")
    func layout() {
        let picture = CGSize(width: 1600, height: 1000), view = CGSize(width: 400, height: 800)
        func frame(_ zoom: Double, _ x: Double, _ y: Double) -> CGRect {
            ScreenLayout.frame(for: picture, in: view, zoom: zoom, pointer: CGPoint(x: x, y: y))
        }
        #expect(frame(1, 0.9, 0.9) == CGRect(x: 0, y: 275, width: 400, height: 250))
        // The pointer is in the middle.
        #expect(frame(2, 0.5, 0.5) == CGRect(x: -200, y: 150, width: 800, height: 500))
        // The picture's edges stop at the view's edges.
        #expect(frame(2, 0, 0).minX == 0)
        #expect(frame(2, 1, 1).maxX == 400)
        #expect(frame(4, 0.5, 0.5) == CGRect(x: -600, y: -100, width: 1600, height: 1000))
        #expect(frame(100, 0, 0).width == 2400)
        #expect(ScreenLayout.frame(for: .zero, in: view, zoom: 1, pointer: nil) == .zero)
    }
}

/// A display that shows what a test tells it to.
@MainActor
final class PretendDisplay {
    static let size = (width: 640, height: 400)
    let frames: AsyncThrowingStream<ScreenFrame, any Error>
    let continuation: AsyncThrowingStream<ScreenFrame, any Error>.Continuation
    let sound: AsyncStream<Data>
    let soundContinuation: AsyncStream<Data>.Continuation
    private let ended = Mutex(false)
    var isCapturing: Bool { !ended.withLock { $0 } }

    init() {
        (frames, continuation) = AsyncThrowingStream.makeStream(bufferingPolicy: .bufferingNewest(1))
        (sound, soundContinuation) = AsyncStream.makeStream()
        continuation.onTermination = { [weak self] _ in self?.ended.withLock { $0 = true } }
    }

    /// Shows a grey of this brightness, from 16 to 235.
    func show(_ brightness: UInt8, pointer: CGPoint? = nil) {
        continuation.yield(ScreenFrame(picture: Self.picture(brightness), pointer: pointer))
    }

    static func picture(_ brightness: UInt8) -> CVPixelBuffer {
        var made: CVPixelBuffer?
        CVPixelBufferCreate(nil, size.width, size.height, kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange, [kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary, &made)
        let picture = made!
        CVPixelBufferLockBaseAddress(picture, [])
        defer { CVPixelBufferUnlockBaseAddress(picture, []) }
        for (plane, value) in [(0, brightness), (1, 128)] {
            memset(CVPixelBufferGetBaseAddressOfPlane(picture, plane)!, Int32(value), CVPixelBufferGetBytesPerRowOfPlane(picture, plane) * CVPixelBufferGetHeightOfPlane(picture, plane))
        }
        return picture
    }
}

/// Decodes packets as the phone does, and notes the brightness of each picture.
@MainActor
final class Viewer {
    let stream: ScreenStream
    var packets: [VideoPacket] = []
    var brightness: [Int] = []
    /// Whether to tell the Mac about each frame.
    var answers = true
    private var unpacker = VideoUnpacker()
    private var session: VTDecompressionSession?

    init(_ stream: ScreenStream) {
        self.stream = stream
        stream.onPacket = { [weak self] packet in
            guard let self else { return }
            packets.append(packet)
            brightness.append(decode(packet) ?? -1)
            if answers { stream.shown(packet) }
        }
    }

    private func decode(_ packet: VideoPacket) -> Int? {
        guard let sample = unpacker.sampleBuffer(for: packet) else { return nil }
        if packet.isKeyframe {
            VTDecompressionSessionCreate(allocator: nil, formatDescription: sample.formatDescription!, decoderSpecification: nil, imageBufferAttributes: [kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange] as CFDictionary, outputCallback: nil, decompressionSessionOut: &session)
        }
        guard let session else { return nil }
        let result = Mutex<Int?>(nil)
        VTDecompressionSessionDecodeFrame(session, sampleBuffer: sample, flags: [], infoFlagsOut: nil) { _, _, picture, _, _ in
            guard let picture else { return }
            CVPixelBufferLockBaseAddress(picture, .readOnly)
            defer { CVPixelBufferUnlockBaseAddress(picture, .readOnly) }
            let row = CVPixelBufferGetHeight(picture) / 2 * CVPixelBufferGetBytesPerRowOfPlane(picture, 0)
            let value = CVPixelBufferGetBaseAddressOfPlane(picture, 0)!.load(fromByteOffset: row + CVPixelBufferGetWidth(picture) / 2, as: UInt8.self)
            result.withLock { $0 = Int(value) }
        }
        VTDecompressionSessionWaitForAsynchronousFrames(session)
        return result.withLock { $0 }
    }
}

@MainActor
@Suite("The Mac's screen on the phone", .serialized, .timeLimit(.minutes(1)))
struct ScreenTests {
    let host = RecordingHost()
    let server: RemoteServer
    let client: RemoteClient

    init() {
        server = RemoteServer(name: "Test Mac", identity: DeviceIdentity(), host: host, trustedDevices: TrustedDevices(defaults: nil), advertise: false)
        client = RemoteClient(name: "Phone", identity: { [phone = DeviceIdentity()] in phone }, trustedMacs: TrustedDevices(defaults: nil), defaults: nil)
    }

    /// Pairs the phone and leaves the remote connected.
    private func connect() async throws {
        server.start()
        await eventually { server.listeningPort != nil }
        client.connect(host: "127.0.0.1", port: try #require(server.listeningPort))
        await eventuallyAsksForCode(client)
        client.pairing.submit(server.pairing.requests.first?.code ?? "")
        await eventually { client.isConnected }
    }

    private func offer(_ displays: [UInt32: PretendDisplay]) {
        host.onCapture = { id in
            let id = id ?? 1
            return ScreenCapture(displays: [MacDisplay(id: 1, name: "Studio Display"), MacDisplay(id: 2, name: "TV")], displayID: id, frames: displays[id]!.frames)
        }
    }

    @Test("Frames arrive in order and look right, with the pointer")
    func showsFrames() async throws {
        try await connect()
        let display = PretendDisplay()
        offer([1: display])
        let viewer = Viewer(try await client.openScreen())
        viewer.stream.show()
        for (index, brightness) in [UInt8(40), 120, 200].enumerated() {
            display.show(brightness, pointer: CGPoint(x: 0.5, y: 0.25))
            await eventually { viewer.packets.count == index + 1 }
        }
        #expect(viewer.stream.state == .showing)
        #expect(viewer.stream.displays.map(\.name) == ["Studio Display", "TV"])
        #expect(viewer.stream.displayID == 1)
        #expect(viewer.packets.map(\.isKeyframe) == [true, false, false])
        #expect(viewer.packets.allSatisfy { $0.pointer == CGPoint(x: 0.5, y: 0.25) })
        for (seen, sent) in zip(viewer.brightness, [40, 120, 200]) { #expect(abs(seen - sent) <= 3) }
        #expect(client.isConnected)
        viewer.stream.close()
    }

    @Test("A still screen is sent a few more times, and then not again")
    func repeatsStillFrame() async throws {
        try await connect()
        let display = PretendDisplay()
        offer([1: display])
        let viewer = Viewer(try await client.openScreen())
        viewer.stream.show()
        display.show(100)
        let count = 1 + ScreenSender.repeats
        await eventually { viewer.packets.count == count }
        try await Task.sleep(for: .milliseconds(600))
        #expect(viewer.packets.count == count)
        viewer.stream.close()
    }

    @Test("A phone that falls behind skips to the newest frame")
    func skipsFrames() async throws {
        // On a busy computer, the frames below take longer than the usual 5 seconds.
        server.screenPatience = .seconds(60)
        try await connect()
        let display = PretendDisplay()
        offer([1: display])
        let viewer = Viewer(try await client.openScreen())
        viewer.answers = false
        viewer.stream.show()
        for step in 0..<20 {
            display.show(UInt8(40 + step * 10))
            try await Task.sleep(for: .milliseconds(30))
        }
        await eventually { viewer.packets.count == 3 }
        try await Task.sleep(for: .milliseconds(300))
        #expect(viewer.packets.count == 3)
        viewer.answers = true
        viewer.stream.shown(try #require(viewer.packets.last))
        await eventually { viewer.packets.count >= 4 }
        #expect(abs(try #require(viewer.brightness.dropFirst(3).first) - 230) <= 4)
        viewer.stream.close()
    }

    @Test("Another display starts with a keyframe, and the first stops being captured")
    func switchesDisplays() async throws {
        try await connect()
        let first = PretendDisplay(), second = PretendDisplay()
        offer([1: first, 2: second])
        let viewer = Viewer(try await client.openScreen())
        viewer.stream.show()
        first.show(50)
        await eventually { viewer.packets.count == 1 }
        viewer.stream.show(2)
        await eventually { viewer.stream.displayID == 2 && !first.isCapturing }
        let before = viewer.packets.count
        second.show(180)
        await eventually { viewer.packets.count > before }
        #expect(viewer.packets[before].isKeyframe)
        #expect(abs(viewer.brightness[before] - 180) <= 3)
        #expect(server.screenViewers.count == 1)
        viewer.stream.close()
    }

    @Test("Closing the screen stops capturing, and leaves the remote connected")
    func closes() async throws {
        try await connect()
        let display = PretendDisplay()
        offer([1: display])
        let viewer = Viewer(try await client.openScreen())
        viewer.stream.show()
        display.show(50)
        await eventually { viewer.packets.count == 1 && server.screenViewers.count == 1 }
        viewer.stream.close()
        await eventually { !display.isCapturing && server.screenViewers.isEmpty }
        #expect(!display.isCapturing)
        #expect(server.screenViewers.isEmpty)
        #expect(client.isConnected && server.clients.count == 1)
    }

    @Test("Capturing stops when the phone doesn't answer, and not while the screen is still")
    func stopsWithoutAnswers() async throws {
        let display = PretendDisplay()
        let sent = Mutex<[Message]>([])
        let sender = ScreenSender(patience: .milliseconds(400)) { message in sent.withLock { $0.append(message) } }
        let frames = { sent.withLock { $0.filter { $0.contentType == .data }.count } }
        var hasEnded = false
        sender.start { ScreenCapture(displays: [], displayID: 1, frames: display.frames) } onEnd: { hasEnded = true }
        display.show(100)
        for number in 1...(1 + ScreenSender.repeats) {
            await eventually { frames() >= number }
            sender.phoneShowed(UInt32(number))
        }
        try await Task.sleep(for: .milliseconds(800))
        #expect(!hasEnded && display.isCapturing)
        display.show(150)
        await eventually { hasEnded && !display.isCapturing }
        #expect(hasEnded && !display.isCapturing)
        await eventually { sent.withLock { (try? $0.last?.decode(ServerMessage.self)) == .screenFailed(message: "The device stopped answering, so the Mac stopped sending its screen.") } }
        #expect(try sent.withLock { try $0.last?.decode(ServerMessage.self) } == .screenFailed(message: "The device stopped answering, so the Mac stopped sending its screen."))
    }

    @Test("The phone says why the screen can't be shown, and can try again")
    func fails() async throws {
        try await connect()
        let viewer = Viewer(try await client.openScreen())
        viewer.stream.show()
        await eventually { viewer.stream.state == .failed(message: "The Mac has no display to show.") }
        #expect(viewer.stream.state == .failed(message: "The Mac has no display to show."))
        #expect(server.screenViewers.isEmpty)
        let display = PretendDisplay()
        offer([1: display])
        viewer.stream.show()
        display.show(90)
        await eventually { viewer.stream.state == .showing }
        display.continuation.finish(throwing: HostError("The display was disconnected."))
        await eventually { viewer.stream.state == .failed(message: "The display was disconnected.") }
        #expect(viewer.stream.state == .failed(message: "The display was disconnected."))
        #expect(server.screenViewers.isEmpty)
        viewer.stream.close()
    }

    @Test("Opening the screen again ends the phone's earlier video")
    func replacesEarlier() async throws {
        try await connect()
        let first = PretendDisplay(), second = PretendDisplay()
        offer([1: first, 2: second])
        let old = Viewer(try await client.openScreen())
        old.stream.show(1)
        first.show(50)
        await eventually { old.packets.count == 1 }
        let new = Viewer(try await client.openScreen())
        new.stream.show(2)
        second.show(60)
        await eventually { new.packets.count >= 1 && old.stream.state == .ended && !first.isCapturing }
        #expect(old.stream.state == .ended)
        #expect(!first.isCapturing)
        #expect(server.screenViewers.count == 1)
        new.stream.close()
    }
}
