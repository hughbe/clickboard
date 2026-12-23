import CoreMedia
import Foundation

/// One frame of the Mac's screen, compressed as HEVC.
///
/// A packet travels as a message of the type `public.data`. All numbers are big-endian:
///
/// | Bytes | Content |
/// | --- | --- |
/// | 4 | The frame's number |
/// | 1 | 1 if the frame can be shown without earlier ones, or 0 |
/// | 4 + 4 | Where the pointer is, as two `Float32` values from 0 to 1, or NaN if it is on another display |
/// | 1 | How many parameter sets follow |
/// | 2 + n | For each parameter set, its length and its bytes |
/// | The rest | The frame, as NAL units that each follow a 4-byte length |
public struct VideoPacket: Sendable, Hashable {
    /// Counts up from 1 on each connection.
    public var number: UInt32
    /// Whether the frame can be shown without the ones before it.
    public var isKeyframe: Bool
    /// Where the pointer is on the screen, from 0 to 1 in each direction, or `nil` if it is on another display.
    public var pointer: CGPoint?
    /// What the decoder needs to know before the first frame. Only keyframes have these.
    public var parameterSets: [Data]
    public var frame: Data

    public init(number: UInt32, isKeyframe: Bool, pointer: CGPoint?, parameterSets: [Data], frame: Data) {
        self.number = number
        self.isKeyframe = isKeyframe
        self.pointer = pointer
        self.parameterSets = parameterSets
        self.frame = frame
    }

    /// Reads a packet, or returns `nil` if the data isn't one.
    public init?(_ data: Data) {
        var rest = data[...]
        func take(_ count: Int) -> Data? {
            guard rest.count >= count else { return nil }
            defer { rest = rest.dropFirst(count) }
            return Data(rest.prefix(count))
        }
        func integer<T: FixedWidthInteger>(_: T.Type) -> T? {
            take(MemoryLayout<T>.size)?.reduce(0) { $0 << 8 | T($1) }
        }
        guard let number = integer(UInt32.self), let keyframe = take(1)?.first,
              let x = integer(UInt32.self), let y = integer(UInt32.self), let sets = take(1)?.first
        else { return nil }
        self.number = number
        isKeyframe = keyframe == 1
        let point = CGPoint(x: Double(Float(bitPattern: x)), y: Double(Float(bitPattern: y)))
        pointer = point.x.isFinite && point.y.isFinite ? point : nil
        parameterSets = []
        for _ in 0..<sets {
            guard let length = integer(UInt16.self), let set = take(Int(length)) else { return nil }
            parameterSets.append(set)
        }
        frame = Data(rest)
        guard !frame.isEmpty else { return nil }
    }

    public var data: Data {
        var data = Data(capacity: frame.count + 256)
        func append(_ value: some FixedWidthInteger) {
            withUnsafeBytes(of: value.bigEndian) { data.append(contentsOf: $0) }
        }
        append(number)
        append(UInt8(isKeyframe ? 1 : 0))
        append((pointer.map { Float($0.x) } ?? .nan).bitPattern)
        append((pointer.map { Float($0.y) } ?? .nan).bitPattern)
        append(UInt8(parameterSets.count))
        for set in parameterSets {
            append(UInt16(set.count))
            data.append(set)
        }
        data.append(frame)
        return data
    }
}

/// Turns packets into sample buffers, which the system can decode and show.
public struct VideoUnpacker {
    private var format: CMVideoFormatDescription?

    public init() {}

    /// The size of the picture in pixels, once a keyframe has arrived.
    public var size: CGSize? {
        format.map { CMVideoFormatDescriptionGetPresentationDimensions($0, usePixelAspectRatio: false, useCleanAperture: true) }
    }

    /// Makes a sample buffer to show at once, or returns `nil` if the packet is damaged or no keyframe
    /// has arrived yet.
    public mutating func sampleBuffer(for packet: VideoPacket) -> CMSampleBuffer? {
        if packet.isKeyframe { format = Self.format(from: packet.parameterSets) }
        guard let format else { return nil }
        let count = packet.frame.count
        var block: CMBlockBuffer?
        guard CMBlockBufferCreateWithMemoryBlock(
            allocator: nil, memoryBlock: nil, blockLength: count, blockAllocator: nil, customBlockSource: nil,
            offsetToData: 0, dataLength: count, flags: kCMBlockBufferAssureMemoryNowFlag, blockBufferOut: &block
        ) == noErr, let block else { return nil }
        let copied = packet.frame.withUnsafeBytes { bytes in
            bytes.baseAddress.map { CMBlockBufferReplaceDataBytes(with: $0, blockBuffer: block, offsetIntoDestination: 0, dataLength: count) }
        }
        guard copied == noErr else { return nil }
        var sample: CMSampleBuffer?
        var size = count
        var timing = CMSampleTimingInfo(duration: .invalid, presentationTimeStamp: CMTime(value: CMTimeValue(packet.number), timescale: 30), decodeTimeStamp: .invalid)
        guard CMSampleBufferCreateReady(
            allocator: nil, dataBuffer: block, formatDescription: format, sampleCount: 1, sampleTimingEntryCount: 1,
            sampleTimingArray: &timing, sampleSizeEntryCount: 1, sampleSizeArray: &size, sampleBufferOut: &sample
        ) == noErr, let sample else { return nil }
        sample.sampleAttachments[0][.displayImmediately] = true
        if !packet.isKeyframe { sample.sampleAttachments[0][.notSync] = true }
        return sample
    }

    private static func format(from sets: [Data]) -> CMVideoFormatDescription? {
        // The system needs the video, sequence and picture parameter sets.
        guard sets.count >= 3, sets.allSatisfy({ !$0.isEmpty }) else { return nil }
        // Joined, so that one pointer reaches them all.
        let joined = [UInt8](sets.joined())
        let sizes = sets.map(\.count)
        var format: CMVideoFormatDescription?
        let status = joined.withUnsafeBufferPointer { bytes in
            var offset = 0
            let pointers = sizes.map { size in
                defer { offset += size }
                return bytes.baseAddress! + offset
            }
            return CMVideoFormatDescriptionCreateFromHEVCParameterSets(
                allocator: nil, parameterSetCount: sets.count, parameterSetPointers: pointers, parameterSetSizes: sizes,
                nalUnitHeaderLength: 4, extensions: nil, formatDescriptionOut: &format
            )
        }
        return status == noErr ? format : nil
    }
}

/// Where to draw the Mac's screen on the phone.
public enum ScreenLayout {
    /// How far the user can zoom in.
    public static let zoomRange = 1.0...6.0

    /// The rectangle to draw the whole picture in. Parts of it are outside the view when it is zoomed in.
    ///
    /// The picture fits in the view when `zoom` is 1. When it is larger, the pointer stays in the middle,
    /// except near the picture's edges, so that no space is wasted beside them.
    public static func frame(for picture: CGSize, in view: CGSize, zoom: Double, pointer: CGPoint?) -> CGRect {
        guard picture.width > 0, picture.height > 0, view.width > 0, view.height > 0 else { return .zero }
        let scale = min(view.width / picture.width, view.height / picture.height) * min(max(zoom, zoomRange.lowerBound), zoomRange.upperBound)
        let size = CGSize(width: picture.width * scale, height: picture.height * scale)
        func origin(_ length: Double, in space: Double, pointer: Double) -> Double {
            // A side that fits is centred.
            guard length > space else { return (space - length) / 2 }
            return min(max(space / 2 - pointer * length, space - length), 0)
        }
        let pointer = pointer ?? CGPoint(x: 0.5, y: 0.5)
        return CGRect(
            x: origin(size.width, in: view.width, pointer: pointer.x),
            y: origin(size.height, in: view.height, pointer: pointer.y),
            width: size.width, height: size.height
        )
    }

    /// The point of the picture under a touch, from 0 to 1 in each direction, or `nil` if the touch is
    /// beside the picture.
    public static func point(at location: CGPoint, in frame: CGRect) -> CGPoint? {
        guard frame.width > 0, frame.height > 0, frame.contains(location) else { return nil }
        return nearestPoint(to: location, in: frame)
    }

    /// The same, but for a touch beside the picture, the nearest point of the picture.
    public static func nearestPoint(to location: CGPoint, in frame: CGRect) -> CGPoint {
        guard frame.width > 0, frame.height > 0 else { return .zero }
        return CGPoint(
            x: min(max((location.x - frame.minX) / frame.width, 0), 1),
            y: min(max((location.y - frame.minY) / frame.height, 0), 1)
        )
    }
}

/// Finds the points of the picture that the user taps.
///
/// The second tap of a double tap is never exactly where the first was. The Mac counts two clicks as a
/// double click only if they are close together, so taps that follow each other quickly get the same point.
public struct TapLocator: Sendable {
    private static let repeatTime: TimeInterval = 0.5
    private static let repeatDistance = 30.0

    private var last: (location: CGPoint, time: TimeInterval, point: CGPoint)?

    public init() {}

    /// The point under a tap, or `nil` if the tap was beside the picture.
    ///
    /// - Parameters:
    ///   - location: Where the user tapped.
    ///   - frame: Where the picture is, in the same coordinates.
    ///   - time: When the user tapped, in seconds.
    public mutating func point(at location: CGPoint, in frame: CGRect, time: TimeInterval) -> CGPoint? {
        guard var point = ScreenLayout.point(at: location, in: frame) else {
            last = nil
            return nil
        }
        if let last, time - last.time < Self.repeatTime,
           hypot(location.x - last.location.x, location.y - last.location.y) < Self.repeatDistance {
            point = last.point
        }
        last = (location, time, point)
        return point
    }
}
