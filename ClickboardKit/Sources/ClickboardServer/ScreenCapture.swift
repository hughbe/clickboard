import ClickboardKit
import CoreVideo
import Foundation

/// One picture of a display.
public struct ScreenFrame: @unchecked Sendable {
    /// Nothing changes the buffer after it is captured, so it is safe to share.
    public let picture: CVPixelBuffer
    /// Where the pointer is on the display, from 0 to 1 in each direction, or `nil` if it is on another one.
    public let pointer: CGPoint?

    public init(picture: CVPixelBuffer, pointer: CGPoint?) {
        self.picture = picture
        self.pointer = pointer
    }
}

/// A display that is being captured. Capturing ends when nothing reads ``frames`` any more.
public struct ScreenCapture: Sendable {
    /// All the displays that could be captured.
    public var displays: [MacDisplay]
    /// The display in the frames.
    public var displayID: UInt32
    /// A frame whenever the display changes. It should keep only the newest frame that hasn't been read.
    public var frames: AsyncThrowingStream<ScreenFrame, any Error>
    /// What the computer plays, as ``SoundPacket/samples``, or `nil` if it isn't captured.
    public var sound: AsyncStream<Data>?

    public init(displays: [MacDisplay], displayID: UInt32, frames: AsyncThrowingStream<ScreenFrame, any Error>, sound: AsyncStream<Data>? = nil) {
        self.displays = displays
        self.displayID = displayID
        self.frames = frames
        self.sound = sound
    }
}

#if os(macOS)
import AppKit
import ScreenCaptureKit

/// Captures a display with ScreenCaptureKit.
enum ScreenRecorder {
    /// The longest side of a frame, in pixels. It keeps small text readable when the user zooms in.
    private static let maximumLength = 2560.0
    private static let framesPerSecond: CMTimeScale = 30

    @MainActor
    static func capture(_ display: UInt32?, withSound: Bool) async throws -> ScreenCapture {
        let content: SCShareableContent
        do {
            content = try await SCShareableContent.current
        } catch {
            throw HostError("Clickboard couldn’t read the Mac’s screen. \(error.localizedDescription)")
        }
        let main = CGMainDisplayID()
        guard let shown = content.displays.first(where: { $0.displayID == display })
            ?? content.displays.first(where: { $0.displayID == main }) ?? content.displays.first
        else { throw HostError("The Mac has no display to show.") }

        let filter = SCContentFilter(display: shown, excludingWindows: [])
        let pixels = CGSize(width: filter.contentRect.width * Double(filter.pointPixelScale), height: filter.contentRect.height * Double(filter.pointPixelScale))
        let scale = min(1, maximumLength / max(pixels.width, pixels.height, 1))
        let configuration = SCStreamConfiguration()
        // Video needs even sizes.
        configuration.width = Int(pixels.width * scale / 2) * 2
        configuration.height = Int(pixels.height * scale / 2) * 2
        configuration.minimumFrameInterval = CMTime(value: 1, timescale: framesPerSecond)
        configuration.pixelFormat = kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
        configuration.colorMatrix = CGDisplayStream.yCbCrMatrix_ITU_R_709_2
        configuration.showsCursor = true
        // Some frames are held while they are compressed.
        configuration.queueDepth = 6
        configuration.capturesAudio = withSound
        configuration.sampleRate = Int(SoundPacket.sampleRate)
        configuration.channelCount = SoundPacket.channels

        let names = Dictionary(NSScreen.screens.compactMap { screen in
            (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? UInt32).map { ($0, screen.localizedName) }
        }, uniquingKeysWith: { first, _ in first })
        let displays = content.displays.map { MacDisplay(id: $0.displayID, name: names[$0.displayID] ?? "Display") }

        let (frames, continuation) = AsyncThrowingStream.makeStream(of: ScreenFrame.self, bufferingPolicy: .bufferingNewest(1))
        // Holds about half a second. The rest is left out while the network is busy.
        let (sound, soundContinuation) = AsyncStream.makeStream(of: Data.self, bufferingPolicy: .bufferingNewest(25))
        let output = Output(display: shown.displayID, continuation: continuation, sound: soundContinuation)
        let stream = SCStream(filter: filter, configuration: configuration, delegate: output)
        do {
            try stream.addStreamOutput(output, type: .screen, sampleHandlerQueue: output.queue)
            if withSound { try stream.addStreamOutput(output, type: .audio, sampleHandlerQueue: output.soundQueue) }
            try await stream.startCapture()
        } catch {
            throw HostError("Clickboard couldn’t capture the Mac’s screen. \(error.localizedDescription)")
        }
        let recording = Recording(stream: stream, output: output)
        continuation.onTermination = { _ in recording.stop() }
        return ScreenCapture(displays: displays, displayID: shown.displayID, frames: frames, sound: withSound ? sound : nil)
    }

    /// The system delivers `Float` samples, usually with a buffer for each channel.
    nonisolated static func samples(in sample: CMSampleBuffer) -> Data? {
        guard let format = sample.formatDescription?.audioStreamBasicDescription, format.mBitsPerChannel == 32,
              format.mFormatFlags & kAudioFormatFlagIsFloat != 0
        else { return nil }
        return try? sample.withAudioBufferList { list, _ in
            let buffers = list.map { UnsafeBufferPointer<Float>($0) }
            guard let first = buffers.first, !first.isEmpty else { return nil }
            if buffers.count > 1 {
                let second = buffers[1]
                return SoundPacket.samples(count: min(first.count, second.count)) { (first[$0], second[$0]) }
            }
            let channels = Int(format.mChannelsPerFrame)
            guard channels > 0 else { return nil }
            return SoundPacket.samples(count: first.count / channels) { (first[$0 * channels], first[$0 * channels + channels - 1]) }
        }
    }

    /// Keeps the stream and its output alive until capturing ends.
    private final class Recording: @unchecked Sendable {
        private let stream: SCStream
        private let output: Output

        init(stream: SCStream, output: Output) {
            self.stream = stream
            self.output = output
        }

        func stop() {
            output.sound.finish()
            // This fails if the stream has already stopped by itself, which is fine.
            Task { try? await self.stream.stopCapture() }
        }
    }

    private final class Output: NSObject, SCStreamOutput, SCStreamDelegate, Sendable {
        let queue = DispatchQueue(label: "Clickboard screen capture", qos: .userInteractive)
        let soundQueue = DispatchQueue(label: "Clickboard sound capture", qos: .userInteractive)
        let sound: AsyncStream<Data>.Continuation
        private let display: CGDirectDisplayID
        private let continuation: AsyncThrowingStream<ScreenFrame, any Error>.Continuation

        init(
            display: CGDirectDisplayID, continuation: AsyncThrowingStream<ScreenFrame, any Error>.Continuation,
            sound: AsyncStream<Data>.Continuation
        ) {
            self.display = display
            self.continuation = continuation
            self.sound = sound
        }

        func stream(_ stream: SCStream, didOutputSampleBuffer sample: CMSampleBuffer, of type: SCStreamOutputType) {
            if type == .audio {
                if let samples = ScreenRecorder.samples(in: sample) { sound.yield(samples) }
                return
            }
            let attachments = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]]
            // The other kinds of frame have no picture, for example because nothing has changed.
            guard type == .screen, let status = attachments?.first?[.status] as? Int, status == SCFrameStatus.complete.rawValue,
                  let picture = sample.imageBuffer
            else { return }
            continuation.yield(ScreenFrame(picture: picture, pointer: pointer))
        }

        func stream(_ stream: SCStream, didStopWithError error: any Error) {
            continuation.finish(throwing: HostError("The Mac stopped showing its screen. \(error.localizedDescription)"))
        }

        private var pointer: CGPoint? {
            let bounds = CGDisplayBounds(display)
            guard let location = CGEvent(source: nil)?.location, bounds.contains(location) else { return nil }
            return CGPoint(x: (location.x - bounds.minX) / bounds.width, y: (location.y - bounds.minY) / bounds.height)
        }
    }
}
#endif
