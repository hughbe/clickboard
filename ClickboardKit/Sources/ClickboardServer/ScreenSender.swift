import ClickboardKit
import Communicate
import CoreMedia
import Foundation
import VideoToolbox

/// Compresses the frames of a capture and sends them to a phone.
@MainActor
final class ScreenSender {
    /// How many frames can be on their way to the phone. More would only make the picture late.
    private static let maximumUnshown: UInt32 = 3
    /// How long the screen has to stay the same before its last frame is sent again.
    private static let pause = Duration.milliseconds(200)
    /// How often to send the last frame again. The first time a frame is sent it may be blurred, because
    /// it has to be small, and each repeat adds detail.
    static let repeats = 4

    private let send: @Sendable (Message) async throws -> Void
    /// How long to wait for the phone to show a frame. A phone that was suspended or has left the network
    /// can't say that it no longer shows the screen.
    private let patience: Duration
    /// When the phone last showed a frame, or when the first frame after that was sent.
    private var lastAnswer = ContinuousClock.now
    private var task: Task<Void, Never>?
    private var lastSent: UInt32 = 0
    private var lastShown: UInt32 = 0
    /// The newest frame that hasn't been sent.
    private var pending: ScreenFrame?
    private var waiter: CheckedContinuation<Void, Never>?

    init(patience: Duration = .seconds(5), send: @escaping @Sendable (Message) async throws -> Void) {
        self.patience = patience
        self.send = send
    }

    /// Sends a new capture instead of the current one.
    ///
    /// - Parameter onEnd: Called if the capture fails or ends by itself.
    func start(_ capture: @escaping @MainActor () async throws -> ScreenCapture, onEnd: @escaping @MainActor () -> Void) {
        let previous = task
        stop()
        task = Task {
            // Its last frame must not arrive after the first new one.
            await previous?.value
            guard !Task.isCancelled else { return }
            do {
                try await run(try await capture())
            } catch {
                guard !Task.isCancelled else { return }
                onEnd()
                try? await send(.clickboard(ServerMessage.screenFailed(message: error.localizedDescription)))
            }
        }
    }

    func stop() {
        task?.cancel()
        task = nil
        wake()
    }

    func phoneShowed(_ frame: UInt32) {
        // Ignore numbers that were never sent, because they would stop the frames from being held back.
        guard frame <= lastSent else { return }
        lastShown = max(lastShown, frame)
        lastAnswer = .now
        wake()
    }

    private func run(_ capture: ScreenCapture) async throws {
        try await send(.clickboard(ServerMessage.screen(displays: capture.displays, showing: capture.displayID)))
        let encoder = ScreenEncoder()
        var ending: Result<Void, any Error>?
        pending = nil
        let reader = Task {
            do {
                for try await frame in capture.frames {
                    pending = frame
                    wake()
                }
                ending = .failure(HostError("The Mac stopped showing its screen."))
            } catch {
                ending = .failure(error)
            }
            wake()
        }
        defer { reader.cancel() }

        var last: ScreenFrame?
        var repeatsLeft = 0
        while true {
            try Task.checkCancellation()
            if lastSent != lastShown, ContinuousClock.now - lastAnswer >= patience {
                throw HostError("The iPhone stopped answering, so the Mac stopped sending its screen.")
            }
            if lastSent - lastShown < Self.maximumUnshown, let frame = pending {
                pending = nil
                last = frame
                repeatsLeft = Self.repeats
                try await send(frame, with: encoder)
            } else if let ending {
                try ending.get()
            } else if lastSent == lastShown, repeatsLeft > 0, let frame = last {
                await wait(atMost: Self.pause)
                guard pending == nil, ending == nil, !Task.isCancelled else { continue }
                repeatsLeft -= 1
                try await send(frame, with: encoder)
            } else {
                await wait(atMost: lastSent == lastShown ? nil : patience - (ContinuousClock.now - lastAnswer))
            }
        }
    }

    private func send(_ frame: ScreenFrame, with encoder: ScreenEncoder) async throws {
        guard let encoded = try await encoder.encode(frame.picture) else { return }
        if lastSent == lastShown { lastAnswer = .now }
        lastSent += 1
        let packet = VideoPacket(
            number: lastSent, isKeyframe: encoded.isKeyframe, pointer: frame.pointer,
            parameterSets: encoded.parameterSets, frame: encoded.data
        )
        try await send(.data(packet.data))
    }

    /// Waits until something changes, or for a time.
    private func wait(atMost time: Duration? = nil) async {
        let alarm = time.map { time in
            Task {
                guard (try? await Task.sleep(for: time)) != nil else { return }
                wake()
            }
        }
        await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                if Task.isCancelled { continuation.resume() } else { waiter = continuation }
            }
        } onCancel: {
            Task { @MainActor in self.wake() }
        }
        alarm?.cancel()
    }

    private func wake() {
        waiter?.resume()
        waiter = nil
    }
}

/// Compresses pictures as HEVC. The first frame is a keyframe, and so is each one after the size of the
/// picture changes.
final class ScreenEncoder: @unchecked Sendable {
    struct Frame: Sendable {
        var data: Data
        var isKeyframe: Bool
        var parameterSets: [Data]
    }

    /// Everything below is used only on this queue.
    private let queue = DispatchQueue(label: "Clickboard screen encoder", qos: .userInteractive)
    private var session: VTCompressionSession?
    private var size = (width: 0, height: 0)
    private var count: CMTimeValue = 0

    deinit {
        if let session { VTCompressionSessionInvalidate(session) }
    }

    /// Compresses a picture, or returns `nil` if the encoder left it out.
    func encode(_ picture: CVPixelBuffer) async throws -> Frame? {
        nonisolated(unsafe) let picture = picture
        return try await withCheckedThrowingContinuation { continuation in
            queue.async {
                do {
                    let session = try self.session(for: picture)
                    self.count += 1
                    let time = CMTime(value: self.count, timescale: 30)
                    // The system calls this once for each frame, unless it returns an error.
                    let status = VTCompressionSessionEncodeFrame(
                        session, imageBuffer: picture, presentationTimeStamp: time, duration: .invalid, frameProperties: nil, infoFlagsOut: nil
                    ) { status, _, sample in
                        if status != noErr {
                            continuation.resume(throwing: Self.error(status))
                        } else {
                            continuation.resume(returning: sample.flatMap(Self.frame))
                        }
                    }
                    guard status == noErr else { return continuation.resume(throwing: Self.error(status)) }
                    // Otherwise some encoders wait for later frames, which may not come for a long time.
                    VTCompressionSessionCompleteFrames(session, untilPresentationTimeStamp: time)
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    private func session(for picture: CVPixelBuffer) throws -> VTCompressionSession {
        let new = (width: CVPixelBufferGetWidth(picture), height: CVPixelBufferGetHeight(picture))
        if let session, new == size { return session }
        if let session { VTCompressionSessionInvalidate(session) }
        session = nil
        var made: VTCompressionSession?
        var status = noErr
        // Not every Mac's encoder has the mode with the shortest delay.
        for specification in [[kVTVideoEncoderSpecification_EnableLowLatencyRateControl: true] as CFDictionary, nil] {
            status = VTCompressionSessionCreate(
                allocator: nil, width: Int32(new.width), height: Int32(new.height), codecType: kCMVideoCodecType_HEVC,
                encoderSpecification: specification, imageBufferAttributes: nil, compressedDataAllocator: nil,
                outputCallback: nil, refcon: nil, compressionSessionOut: &made
            )
            if status == noErr { break }
        }
        guard status == noErr, let made else { throw Self.error(status) }
        // About 0.1 bits for each pixel of each frame, which is 12 Mbit/s for the largest picture.
        let bitRate = new.width * new.height * 3
        let properties: [CFString: Any] = [
            kVTCompressionPropertyKey_RealTime: true,
            kVTCompressionPropertyKey_AllowFrameReordering: false,
            kVTCompressionPropertyKey_ExpectedFrameRate: 30,
            kVTCompressionPropertyKey_AverageBitRate: bitRate,
            // Without this limit, text was too blurred to read just after the whole screen changed. With a
            // much lower one, the encoder left out frames.
            kVTCompressionPropertyKey_MaxAllowedFrameQP: 38,
            // The network doesn't lose frames, so the phone needs a keyframe only at the start.
            kVTCompressionPropertyKey_MaxKeyFrameInterval: 100_000,
            kVTCompressionPropertyKey_ProfileLevel: kVTProfileLevel_HEVC_Main_AutoLevel,
        ]
        // Encoders ignore the properties that they don't have.
        for (key, value) in properties { VTSessionSetProperty(made, key: key, value: value as CFTypeRef) }
        session = made
        size = new
        return made
    }

    private static func frame(from sample: CMSampleBuffer) -> Frame? {
        guard let block = sample.dataBuffer, let data = try? block.dataBytes(), !data.isEmpty else { return nil }
        let isKeyframe = !((sample.sampleAttachments.first?[.notSync] as? Bool) ?? false)
        return Frame(data: data, isKeyframe: isKeyframe, parameterSets: isKeyframe ? sample.formatDescription.map(parameterSets) ?? [] : [])
    }

    private static func parameterSets(of format: CMFormatDescription) -> [Data] {
        var count = 0
        CMVideoFormatDescriptionGetHEVCParameterSetAtIndex(
            format, parameterSetIndex: 0, parameterSetPointerOut: nil, parameterSetSizeOut: nil, parameterSetCountOut: &count, nalUnitHeaderLengthOut: nil
        )
        return (0..<count).compactMap { index in
            var pointer: UnsafePointer<UInt8>?
            var size = 0
            guard CMVideoFormatDescriptionGetHEVCParameterSetAtIndex(
                format, parameterSetIndex: index, parameterSetPointerOut: &pointer, parameterSetSizeOut: &size, parameterSetCountOut: nil, nalUnitHeaderLengthOut: nil
            ) == noErr, let pointer else { return nil }
            return Data(bytes: pointer, count: size)
        }
    }

    private static func error(_ status: OSStatus) -> HostError {
        HostError("The Mac couldn’t compress the picture of its screen (error \(status)).")
    }
}
