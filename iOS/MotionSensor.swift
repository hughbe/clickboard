import ClickboardKit
import CoreMotion
import UIKit

/// The iPhone's gyroscope and accelerometer, combined by Core Motion.
@MainActor
enum MotionSensor {
    struct Reading: Sendable {
        var timestamp: TimeInterval
        /// Radians per second.
        var rotationRate: SIMD3<Double>
        /// The direction of gravity, in units of g.
        var gravity: SIMD3<Double>
        /// The acceleration that Core Motion doesn't attribute to gravity, in units of g.
        var userAcceleration: SIMD3<Double>

        var forAirMouse: AirMouse.Reading {
            AirMouse.Reading(timestamp: timestamp, rotationRate: rotationRate, gravity: gravity)
        }

        /// Adds the two accelerations back together. Core Motion can mistake a long push for a
        /// tilt, and the table mouse separates them more accurately because it knows that the
        /// phone lies flat.
        var forTableMouse: TableMouse.Reading {
            TableMouse.Reading(timestamp: timestamp, acceleration: gravity + userAcceleration, rotationRate: rotationRate)
        }
    }

    private static let manager = CMMotionManager()
    /// Counts the streams, so that one that ends late doesn't stop the sensors for the next.
    private static var generation = 0

    /// Whether the device has motion sensors and is small enough to point with. An iPad isn't.
    static var isAvailable: Bool { manager.isDeviceMotionAvailable && UIDevice.current.userInterfaceIdiom == .phone }

    /// Readings at the given rate, until the consuming task is cancelled.
    static func readings(perSecond rate: Double) -> AsyncStream<Reading> {
        generation += 1
        let current = generation
        return AsyncStream { continuation in
            manager.deviceMotionUpdateInterval = 1 / rate
            manager.startDeviceMotionUpdates(to: .main) { motion, _ in
                guard let motion else { return }
                continuation.yield(Reading(
                    timestamp: motion.timestamp,
                    rotationRate: [motion.rotationRate.x, motion.rotationRate.y, motion.rotationRate.z],
                    gravity: [motion.gravity.x, motion.gravity.y, motion.gravity.z],
                    userAcceleration: [motion.userAcceleration.x, motion.userAcceleration.y, motion.userAcceleration.z]
                ))
            }
            continuation.onTermination = { _ in
                Task { @MainActor in
                    if generation == current { manager.stopDeviceMotionUpdates() }
                }
            }
        }
    }
}
