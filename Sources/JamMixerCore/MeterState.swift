import Foundation

public struct StereoMeterReading: Sendable, Equatable {
    public var rmsLeft: Float = 0.0
    public var rmsRight: Float = 0.0
    public var peakLeft: Float = 0.0
    public var peakRight: Float = 0.0

    public init(rmsLeft: Float = 0, rmsRight: Float = 0, peakLeft: Float = 0, peakRight: Float = 0) {
        self.rmsLeft = rmsLeft
        self.rmsRight = rmsRight
        self.peakLeft = peakLeft
        self.peakRight = peakRight
    }

    public var maxPeak: Float {
        max(peakLeft, peakRight)
    }

    public var combinedRMS: Float {
        Float((0.5 * (Double(rmsLeft) * Double(rmsLeft) + Double(rmsRight) * Double(rmsRight))).squareRoot())
    }

    public var rmsLeftDB: Double { DSPMath.linearToDB(Double(rmsLeft)) }
    public var rmsRightDB: Double { DSPMath.linearToDB(Double(rmsRight)) }
    public var combinedRMSDB: Double { DSPMath.linearToDB(Double(combinedRMS)) }
    public var peakLeftDB: Double { DSPMath.linearToDB(Double(peakLeft)) }
    public var peakRightDB: Double { DSPMath.linearToDB(Double(peakRight)) }
    public var maxPeakDB: Double { DSPMath.linearToDB(Double(maxPeak)) }
}

/// Sample-by-sample meter tracker (callback-size invariant).
/// Tracks both smooth ballistic meters for 60 Hz UI display and exact resettable window RMS/peak accumulators.
public struct RealTimeStereoMeter: Sendable {
    // Smooth UI ballistics (per-sample constants @ 48 kHz: ~60 ms RMS integration, ~350 ms peak release)
    private let rmsCoeff: Double
    private let peakDecayPerSample: Float

    private var emaMeanSquareL: Double = 0.0
    private var emaMeanSquareR: Double = 0.0
    private var ballisticPeakL: Float = 0.0
    private var ballisticPeakR: Float = 0.0

    // Exact pre-protection window accumulators
    private var windowSumSquaresL: Double = 0.0
    private var windowSumSquaresR: Double = 0.0
    private var windowPeakL: Float = 0.0
    private var windowPeakR: Float = 0.0
    private var windowFrames: UInt64 = 0

    public init(sampleRate: Double = AudioConstants.sampleRateDouble) {
        self.rmsCoeff = exp(-1.0 / (0.060 * sampleRate))
        self.peakDecayPerSample = Float(exp(-1.0 / (0.350 * sampleRate)))
    }

    @inline(__always)
    public mutating func observe(left: Float, right: Float) {
        let absL = abs(left)
        let absR = abs(right)

        let oneMinus = 1.0 - rmsCoeff
        emaMeanSquareL = rmsCoeff * emaMeanSquareL + oneMinus * Double(left) * Double(left)
        emaMeanSquareR = rmsCoeff * emaMeanSquareR + oneMinus * Double(right) * Double(right)
        if emaMeanSquareL < 1e-20 { emaMeanSquareL = 0.0 }
        if emaMeanSquareR < 1e-20 { emaMeanSquareR = 0.0 }

        let decayedL = ballisticPeakL * peakDecayPerSample
        let decayedR = ballisticPeakR * peakDecayPerSample
        ballisticPeakL = absL >= decayedL ? absL : (decayedL < 1e-10 ? 0.0 : decayedL)
        ballisticPeakR = absR >= decayedR ? absR : (decayedR < 1e-10 ? 0.0 : decayedR)

        windowSumSquaresL += Double(left) * Double(left)
        windowSumSquaresR += Double(right) * Double(right)
        if absL > windowPeakL { windowPeakL = absL }
        if absR > windowPeakR { windowPeakR = absR }
        windowFrames &+= 1
    }

    public var ballisticReading: StereoMeterReading {
        StereoMeterReading(
            rmsLeft: Float(emaMeanSquareL.squareRoot()),
            rmsRight: Float(emaMeanSquareR.squareRoot()),
            peakLeft: ballisticPeakL,
            peakRight: ballisticPeakR
        )
    }

    public var windowReading: StereoMeterReading {
        guard windowFrames > 0 else { return StereoMeterReading() }
        let invN = 1.0 / Double(windowFrames)
        return StereoMeterReading(
            rmsLeft: Float((windowSumSquaresL * invN).squareRoot()),
            rmsRight: Float((windowSumSquaresR * invN).squareRoot()),
            peakLeft: windowPeakL,
            peakRight: windowPeakR
        )
    }

    public mutating func resetWindow() {
        windowSumSquaresL = 0.0
        windowSumSquaresR = 0.0
        windowPeakL = 0.0
        windowPeakR = 0.0
        windowFrames = 0
    }
}

public struct StripTelemetry: Sendable, Equatable {
    public var activeSourceID: UInt64 = 0
    public var frameCount: Int = 0
    public var playheadFrame: Int = 0
    public var isPlaying: Bool = false
    public var isLooping: Bool = true
    public var trimDB: Double = 0.0
    public var isMuted: Bool = false
    public var currentEffectiveGain: Float = 1.0
    public var ballisticMeter: StereoMeterReading = StereoMeterReading()
    public var windowMeter: StereoMeterReading = StereoMeterReading()

    public init() {}
}

public struct EngineTelemetrySnapshot: Sendable, Equatable {
    public var guitar: StripTelemetry = StripTelemetry()
    public var guide: StripTelemetry = StripTelemetry()

    public var masterTrimDB: Double = 0.0
    public var isMasterMuted: Bool = false
    public var masterCurrentGain: Float = 1.0
    /// Pre-protection stereo sum meters (measured AFTER master trim/mute, BEFORE output safety clamp).
    public var masterBallisticMeter: StereoMeterReading = StereoMeterReading()
    public var masterWindowMeter: StereoMeterReading = StereoMeterReading()

    /// Latched pre-protection overload state (>= 0.0 dBFS / |sample| >= 1.0).
    public var overloadLeftLatched: Bool = false
    public var overloadRightLatched: Bool = false
    public var maxLatchedPeakLinear: Float = 0.0

    public var isGiveMeSpaceHeld: Bool = false
    public var giveMeSpaceTargetOffsetDB: Double = AudioConstants.defaultGiveMeSpaceOffsetDB
    public var giveMeSpaceCurrentOffsetDB: Double = 0.0
    public var giveMeSpaceAttackSeconds: Double = AudioConstants.defaultGiveMeSpaceAttackSeconds
    public var giveMeSpaceReleaseSeconds: Double = AudioConstants.defaultGiveMeSpaceReleaseSeconds

    public var totalRenderedFrames: UInt64 = 0

    public init() {}

    public var isOverloadLatched: Bool {
        overloadLeftLatched || overloadRightLatched
    }

    public var maxLatchedPeakDB: Double {
        DSPMath.linearToDB(Double(maxLatchedPeakLinear))
    }

    public var headroomMarginDB: Double {
        let peakDB = masterBallisticMeter.maxPeakDB
        if peakDB <= AudioConstants.meterFloorDB {
            return 96.0
        }
        return -peakDB
    }
}
