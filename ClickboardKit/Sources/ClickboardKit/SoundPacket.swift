import Foundation

/// About 20 milliseconds of what the Mac plays.
///
/// A packet travels as a message of the type `public.audio`. It is the packet's number as a big-endian
/// `UInt32`, and then the samples. They aren't compressed, which would add a delay and save little: they
/// take 1.5 Mbit/s, and the picture can take 12.
public struct SoundPacket: Sendable, Hashable {
    /// How many samples a second each channel has.
    public static let sampleRate = 48_000.0
    public static let channels = 2
    /// The size of one sample for each channel.
    static let bytesPerFrame = channels * MemoryLayout<Int16>.size

    /// Counts up from 1 on each connection.
    public var number: UInt32
    /// Little-endian `Int16` samples that alternate between the left and right channel.
    public var samples: Data

    public init(number: UInt32, samples: Data) {
        self.number = number
        self.samples = samples
    }

    /// Reads a packet, or returns `nil` if the data isn't one.
    public init?(_ data: Data) {
        guard data.count > 4, (data.count - 4) % Self.bytesPerFrame == 0 else { return nil }
        number = data.prefix(4).reduce(0) { $0 << 8 | UInt32($1) }
        samples = Data(data.dropFirst(4))
    }

    public var data: Data {
        var data = Data(capacity: 4 + samples.count)
        withUnsafeBytes(of: number.bigEndian) { data.append(contentsOf: $0) }
        data.append(samples)
        return data
    }

    /// Makes ``samples`` from values between -1 and 1.
    public static func samples(count: Int, _ sample: (Int) -> (left: Float, right: Float)) -> Data {
        var samples = [Int16]()
        samples.reserveCapacity(count * channels)
        func convert(_ value: Float) -> Int16 {
            value.isFinite ? Int16((min(max(value, -1), 1) * 32_767).rounded()).littleEndian : 0
        }
        for index in 0..<count {
            let (left, right) = sample(index)
            samples.append(convert(left))
            samples.append(convert(right))
        }
        return samples.withUnsafeBytes { Data($0) }
    }
}

/// Leaves out silence, so that a Mac that plays nothing sends nothing.
public struct SilenceGate: Sendable {
    /// How many silent pieces to let through after a sound, which is about 0.3 seconds. The phone waits
    /// for some sound before it starts to play, so it would otherwise never play a very short one.
    static let tail = 15
    private var tailLeft = 0

    public init() {}

    public mutating func passes(_ samples: Data) -> Bool {
        if samples.contains(where: { $0 != 0 }) {
            tailLeft = Self.tail
            return true
        }
        guard tailLeft > 0 else { return false }
        tailLeft -= 1
        return true
    }
}

/// Decides when to play sound that arrives at uneven times.
///
/// It collects a little before it starts, so that a late packet doesn't cause a gap. If too much has
/// collected, it leaves some out, so that the sound doesn't stay late.
public struct SoundQueue: Sendable {
    /// How much sound to collect before playing, in seconds.
    public static let start = 0.1
    /// How much can collect before some is left out, in seconds.
    public static let limit = 0.3

    /// How much sound is waiting to be played, in seconds.
    public private(set) var waiting = 0.0
    public private(set) var isPlaying = false
    private var isCatchingUp = false

    public init() {}

    /// Adds a piece of sound, or returns `false` if it should be left out.
    public mutating func add(_ duration: Double) -> Bool {
        if waiting + duration > Self.limit { isCatchingUp = true }
        if isCatchingUp {
            guard waiting <= Self.start else { return false }
            isCatchingUp = false
        }
        waiting += duration
        if waiting >= Self.start - 0.001 { isPlaying = true }
        return true
    }

    /// Notes that a piece has been played. If it was the last one, playing stops until enough has
    /// collected again.
    public mutating func finish(_ duration: Double) {
        waiting = max(0, waiting - duration)
        guard waiting < 0.001 else { return }
        waiting = 0
        isPlaying = false
    }
}
