import Foundation

/// Sample-accurate finite-duration linear amplitude smoother.
/// - Callback-size invariant (advances strictly per sample).
/// - Guarantees exact target snap (including exact 0.0 digital silence on mute) when the ramp completes.
/// - Reverses smoothly from the instantaneous gain if retargeted mid-ramp.
public struct SampleRampSmoother: Sendable {
    public private(set) var currentGain: Double
    public private(set) var targetGain: Double
    private var stepPerSample: Double
    public private(set) var remainingFrames: Int

    public init(initialGain: Double = 1.0) {
        self.currentGain = initialGain
        self.targetGain = initialGain
        self.stepPerSample = 0.0
        self.remainingFrames = 0
    }

    public mutating func reset(to gain: Double) {
        self.currentGain = gain
        self.targetGain = gain
        self.stepPerSample = 0.0
        self.remainingFrames = 0
    }

    public mutating func setTarget(_ newTarget: Double, rampFrames: Int) {
        self.targetGain = newTarget
        if rampFrames <= 0 || abs(newTarget - currentGain) <= 1e-12 {
            self.currentGain = newTarget
            self.stepPerSample = 0.0
            self.remainingFrames = 0
            return
        }
        self.remainingFrames = rampFrames
        self.stepPerSample = (newTarget - currentGain) / Double(rampFrames)
    }

    @inline(__always)
    public mutating func nextSample() -> Float {
        if remainingFrames > 0 {
            currentGain += stepPerSample
            remainingFrames -= 1
            if remainingFrames == 0 {
                currentGain = targetGain
                stepPerSample = 0.0
            }
        }
        return Float(currentGain)
    }
}

/// Temporary guide-reduction envelope for the "Give me space" hold gesture.
/// - Interpolates smoothly in dB (exponential in amplitude via a single Double multiply per sample).
/// - Leaves the underlying Guide fader and mute state untouched.
/// - Reverses continuously from the instantaneous offset on early release, re-press, or focus loss.
public struct GiveMeSpaceEnvelope: Sendable {
    public private(set) var offsetDB: Double
    public private(set) var attackSeconds: Double
    public private(set) var releaseSeconds: Double
    public let sampleRate: Double

    public private(set) var isHeld: Bool = false
    public private(set) var currentOffsetDB: Double = 0.0
    public private(set) var currentLinearGain: Double = 1.0

    private var targetOffsetDB: Double = 0.0
    private var targetLinearGain: Double = 1.0
    private var deltaDBPerSample: Double = 0.0
    private var linearMultiplierPerSample: Double = 1.0
    public private(set) var remainingFrames: Int = 0

    public init(
        offsetDB: Double = AudioConstants.defaultGiveMeSpaceOffsetDB,
        attackSeconds: Double = AudioConstants.defaultGiveMeSpaceAttackSeconds,
        releaseSeconds: Double = AudioConstants.defaultGiveMeSpaceReleaseSeconds,
        sampleRate: Double = AudioConstants.sampleRateDouble
    ) {
        self.offsetDB = min(max(offsetDB, -60.0), 0.0)
        self.attackSeconds = max(attackSeconds, 0.001)
        self.releaseSeconds = max(releaseSeconds, 0.001)
        self.sampleRate = sampleRate
    }

    public mutating func setHeld(_ held: Bool) {
        guard isHeld != held else { return }
        isHeld = held
        recomputeRamp()
    }

    public mutating func updateParameters(
        offsetDB: Double? = nil,
        attackSeconds: Double? = nil,
        releaseSeconds: Double? = nil
    ) {
        if let offsetDB {
            self.offsetDB = min(max(offsetDB, -60.0), 0.0)
        }
        if let attackSeconds {
            self.attackSeconds = max(attackSeconds, 0.001)
        }
        if let releaseSeconds {
            self.releaseSeconds = max(releaseSeconds, 0.001)
        }
        recomputeRamp()
    }

    private mutating func recomputeRamp() {
        targetOffsetDB = isHeld ? offsetDB : 0.0
        targetLinearGain = isHeld ? DSPMath.dbToLinear(offsetDB) : 1.0

        let distanceDB = targetOffsetDB - currentOffsetDB
        if abs(distanceDB) <= 1e-9 {
            currentOffsetDB = targetOffsetDB
            currentLinearGain = targetLinearGain
            deltaDBPerSample = 0.0
            linearMultiplierPerSample = 1.0
            remainingFrames = 0
            return
        }

        let fullExcursionDB = max(abs(offsetDB), abs(currentOffsetDB), 1e-6)
        let fullSlopeDuration = (distanceDB < 0.0) ? attackSeconds : releaseSeconds
        let proportionalDuration = fullSlopeDuration * (abs(distanceDB) / fullExcursionDB)
        let frames = max(1, Int((proportionalDuration * sampleRate).rounded()))

        remainingFrames = frames
        deltaDBPerSample = distanceDB / Double(frames)
        linearMultiplierPerSample = pow(10.0, deltaDBPerSample / 20.0)
    }

    @inline(__always)
    public mutating func nextSample() -> Float {
        if remainingFrames > 0 {
            currentOffsetDB += deltaDBPerSample
            currentLinearGain *= linearMultiplierPerSample
            remainingFrames -= 1
            if remainingFrames == 0 {
                currentOffsetDB = targetOffsetDB
                currentLinearGain = targetLinearGain
                deltaDBPerSample = 0.0
                linearMultiplierPerSample = 1.0
            }
        }
        return Float(currentLinearGain)
    }
}
