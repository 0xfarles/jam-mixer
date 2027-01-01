import Foundation
import CJamAtomics

public enum StripID: Int, CaseIterable, Sendable, Codable, Identifiable {
    case guitar = 0
    case guide = 1

    public var id: Int { rawValue }

    public var title: String {
        switch self {
        case .guitar: return "Guitar"
        case .guide: return "Guide"
        }
    }

    public var subtitle: String {
        switch self {
        case .guitar: return "FM9 Stand-In / Test WAV"
        case .guide: return "Groove Lab Guide / WAV"
        }
    }
}

public enum AudioConstants {
    public static let sampleRate: Int = 48_000
    public static let sampleRateDouble: Double = 48_000.0
    public static let channelCount: Int = 2

    public static let defaultTrimSmoothingSeconds: Double = 0.010 // 10 ms = 480 samples @ 48 kHz
    public static let defaultGiveMeSpaceOffsetDB: Double = -12.0
    public static let defaultGiveMeSpaceAttackSeconds: Double = 0.500
    public static let defaultGiveMeSpaceReleaseSeconds: Double = 1.000

    public static let minTrimDB: Double = -48.0
    public static let maxTrimDB: Double = 12.0
    public static let meterFloorDB: Double = -96.0
}

public enum DSPMath {
    @inline(__always)
    public static func dbToLinear(_ db: Double) -> Double {
        pow(10.0, db / 20.0)
    }

    @inline(__always)
    public static func linearToDB(_ linear: Double, floorDB: Double = AudioConstants.meterFloorDB) -> Double {
        let floorLinear = pow(10.0, floorDB / 20.0)
        guard linear.isFinite, linear > floorLinear else {
            return floorDB
        }
        return 20.0 * log10(linear)
    }

    public static func formatDB(_ db: Double, floorDB: Double = -90.0) -> String {
        if !db.isFinite || db <= floorDB {
            return "-∞ dB"
        }
        if abs(db) < 0.05 {
            return "0.0 dB"
        }
        return String(format: "%+.1f dB", db)
    }

    public static func formatTrimDB(_ db: Double) -> String {
        if abs(db) < 0.05 {
            return "0.0 dB"
        }
        return String(format: "%+.1f dB", db)
    }
}

/// Plain-old-data view passed to the real-time render thread without ARC traffic.
public struct RawStereoView: @unchecked Sendable {
    public let left: UnsafePointer<Float>?
    public let right: UnsafePointer<Float>?
    public let frameCount: Int
    public let sourceID: UInt64

    public init(left: UnsafePointer<Float>?, right: UnsafePointer<Float>?, frameCount: Int, sourceID: UInt64) {
        self.left = left
        self.right = right
        self.frameCount = frameCount
        self.sourceID = sourceID
    }

    public static let empty = RawStereoView(left: nil, right: nil, frameCount: 0, sourceID: 0)
}

private var nextSourceIDCounter: JamAtomicU64 = {
    var atom = JamAtomicU64()
    jam_atomic_u64_init(&atom, 1)
    return atom
}()

private let sourceIDLock = NSLock()
private var monotonicSourceCounter: UInt64 = 1

private func allocateSourceID() -> UInt64 {
    sourceIDLock.lock()
    defer { sourceIDLock.unlock() }
    let id = monotonicSourceCounter
    monotonicSourceCounter &+= 1
    if monotonicSourceCounter == 0 {
        monotonicSourceCounter = 1
    }
    return id
}

/// Immutable 48 kHz 2-channel planar Float32 audio buffer decoded outside the audio callback.
public final class StereoPCMBuffer: @unchecked Sendable {
    public let sourceID: UInt64
    public let label: String
    public let frameCount: Int
    public let sampleRate: Int

    private let leftStorage: UnsafeMutablePointer<Float>
    private let rightStorage: UnsafeMutablePointer<Float>

    public init(
        frameCount: Int,
        sampleRate: Int = AudioConstants.sampleRate,
        label: String,
        populate: (UnsafeMutablePointer<Float>, UnsafeMutablePointer<Float>, Int) -> Void
    ) {
        precondition(frameCount > 0, "StereoPCMBuffer requires frameCount > 0")
        precondition(sampleRate == AudioConstants.sampleRate, "StereoPCMBuffer requires 48,000 Hz sample rate")
        self.sourceID = allocateSourceID()
        self.label = label
        self.frameCount = frameCount
        self.sampleRate = sampleRate
        self.leftStorage = UnsafeMutablePointer<Float>.allocate(capacity: frameCount)
        self.rightStorage = UnsafeMutablePointer<Float>.allocate(capacity: frameCount)
        self.leftStorage.initialize(repeating: 0.0, count: frameCount)
        self.rightStorage.initialize(repeating: 0.0, count: frameCount)
        populate(self.leftStorage, self.rightStorage, frameCount)
    }

    public convenience init(
        left: [Float],
        right: [Float],
        sampleRate: Int = AudioConstants.sampleRate,
        label: String
    ) {
        precondition(left.count == right.count, "Left and right channels must have identical frame counts")
        precondition(!left.isEmpty, "StereoPCMBuffer cannot be empty")
        self.init(frameCount: left.count, sampleRate: sampleRate, label: label) { lPtr, rPtr, count in
            left.withUnsafeBufferPointer { lSrc in
                if let base = lSrc.baseAddress {
                    lPtr.update(from: base, count: count)
                }
            }
            right.withUnsafeBufferPointer { rSrc in
                if let base = rSrc.baseAddress {
                    rPtr.update(from: base, count: count)
                }
            }
        }
    }

    deinit {
        leftStorage.deinitialize(count: frameCount)
        leftStorage.deallocate()
        rightStorage.deinitialize(count: frameCount)
        rightStorage.deallocate()
    }

    public var durationSeconds: Double {
        Double(frameCount) / Double(sampleRate)
    }

    public var rawView: RawStereoView {
        RawStereoView(
            left: UnsafePointer(leftStorage),
            right: UnsafePointer(rightStorage),
            frameCount: frameCount,
            sourceID: sourceID
        )
    }

    public func leftSample(at index: Int) -> Float {
        precondition(index >= 0 && index < frameCount)
        return leftStorage[index]
    }

    public func rightSample(at index: Int) -> Float {
        precondition(index >= 0 && index < frameCount)
        return rightStorage[index]
    }
}
