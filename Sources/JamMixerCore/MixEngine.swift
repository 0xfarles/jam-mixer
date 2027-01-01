import Foundation
import CJamAtomics

/// POD command transported over a lock-free SPSC ring buffer from UI/control thread to audio thread.
private enum EngineCommand {
    case setSource(strip: StripID, view: RawStereoView, resetPlayhead: Bool)
    case clearSource(strip: StripID)
    case setPlaying(strip: StripID, isPlaying: Bool)
    case stop(strip: StripID, resetToStart: Bool)
    case restart(strip: StripID, autoPlay: Bool)
    case setLooping(strip: StripID, isLooping: Bool)
    case setStripTrimDB(strip: StripID, db: Double, immediate: Bool)
    case setStripMuted(strip: StripID, isMuted: Bool, immediate: Bool)
    case setMasterTrimDB(db: Double, immediate: Bool)
    case setMasterMuted(isMuted: Bool, immediate: Bool)
    case setGiveMeSpaceHeld(isHeld: Bool)
    case configureGiveMeSpace(offsetDB: Double?, attackSeconds: Double?, releaseSeconds: Double?)
    case clearOverloadLatch
    case resetMeasurementWindows
}

/// Preallocated lock-free Single-Producer Single-Consumer command queue.
/// Zero heap allocations, zero locks, and zero ARC traffic on pop().
private final class CommandRingBuffer {
    private let capacity: Int
    private let mask: Int
    private let storage: UnsafeMutablePointer<EngineCommand>
    private var writeIndex = JamAtomicSize()
    private var readIndex = JamAtomicSize()
    private let producerLock = NSLock() // serializes multiple main/control callers on push only; never touched by audio callback

    init(powerOfTwoCapacity: Int = 512) {
        precondition(powerOfTwoCapacity > 0 && (powerOfTwoCapacity & (powerOfTwoCapacity - 1)) == 0)
        self.capacity = powerOfTwoCapacity
        self.mask = powerOfTwoCapacity - 1
        self.storage = UnsafeMutablePointer<EngineCommand>.allocate(capacity: powerOfTwoCapacity)
        self.storage.initialize(repeating: .clearOverloadLatch, count: powerOfTwoCapacity)
        jam_atomic_size_init(&writeIndex, 0)
        jam_atomic_size_init(&readIndex, 0)
    }

    deinit {
        storage.deinitialize(count: capacity)
        storage.deallocate()
    }

    @discardableResult
    func push(_ command: EngineCommand) -> Bool {
        producerLock.lock()
        defer { producerLock.unlock() }

        let w = jam_atomic_size_load_relaxed(&writeIndex)
        let r = jam_atomic_size_load_acquire(&readIndex)
        if w &- r >= capacity {
            return false
        }
        storage[w & mask] = command
        jam_atomic_size_store_release(&writeIndex, w &+ 1)
        return true
    }

    @inline(__always)
    func pop() -> EngineCommand? {
        let r = jam_atomic_size_load_relaxed(&readIndex)
        let w = jam_atomic_size_load_acquire(&writeIndex)
        if r == w {
            return nil
        }
        let cmd = storage[r & mask]
        jam_atomic_size_store_release(&readIndex, r &+ 1)
        return cmd
    }
}

/// Lock-free seqlock telemetry slot so the audio thread publishes telemetry without blocking or locks.
private final class TelemetrySeqlock {
    private var sequence = JamAtomicU64()
    private let slot: UnsafeMutablePointer<EngineTelemetrySnapshot>

    init() {
        jam_atomic_u64_init(&sequence, 0)
        slot = UnsafeMutablePointer<EngineTelemetrySnapshot>.allocate(capacity: 1)
        slot.initialize(to: EngineTelemetrySnapshot())
    }

    deinit {
        slot.deinitialize(count: 1)
        slot.deallocate()
    }

    @inline(__always)
    func publish(_ snapshot: EngineTelemetrySnapshot) {
        let seq0 = jam_atomic_u64_load_relaxed(&sequence)
        jam_atomic_u64_store_release(&sequence, seq0 &+ 1) // odd -> write in progress
        slot.pointee = snapshot
        jam_atomic_u64_store_release(&sequence, seq0 &+ 2) // even -> coherent snapshot ready
    }

    func readLatest() -> EngineTelemetrySnapshot {
        for _ in 0..<16 {
            let seq1 = jam_atomic_u64_load_acquire(&sequence)
            if (seq1 & 1) != 0 {
                continue
            }
            let copy = slot.pointee
            jam_atomic_fence_acquire()
            let seq2 = jam_atomic_u64_load_acquire(&sequence)
            if seq1 == seq2 {
                return copy
            }
        }
        return slot.pointee
    }
}

private struct RealTimeStripState {
    var source: RawStereoView = .empty
    var playheadFrame: Int = 0
    var isPlaying: Bool = false
    var isLooping: Bool = true

    var trimDB: Double = 0.0
    var isMuted: Bool = false
    var smoother: SampleRampSmoother = SampleRampSmoother(initialGain: 1.0)
    var meter: RealTimeStereoMeter = RealTimeStereoMeter()

    mutating func updateTargetGain(rampFrames: Int) {
        let target = isMuted ? 0.0 : DSPMath.dbToLinear(trimDB)
        smoother.setTarget(target, rampFrames: rampFrames)
    }

    func buildTelemetry(extraGainFactor: Float = 1.0) -> StripTelemetry {
        var t = StripTelemetry()
        t.activeSourceID = source.sourceID
        t.frameCount = source.frameCount
        t.playheadFrame = playheadFrame
        t.isPlaying = isPlaying
        t.isLooping = isLooping
        t.trimDB = trimDB
        t.isMuted = isMuted
        t.currentEffectiveGain = Float(smoother.currentGain) * extraGainFactor
        t.ballisticMeter = meter.ballisticReading
        t.windowMeter = meter.windowReading
        return t
    }
}

public struct OfflineRenderResult: Sendable {
    public let left: [Float]
    public let right: [Float]
    public let snapshot: EngineTelemetrySnapshot
}

/// Real-time 48 kHz stereo mixer engine for Guitar + Guide -> Master.
/// - Fully usable offline without a window, hardware audio device, Practice Studio, FM9, or running model.
/// - Audio callback path executes zero heap allocations, zero locks, zero file I/O, and zero logging.
public final class MixEngine: @unchecked Sendable {
    public let sampleRate: Int
    public let trimSmoothingFrames: Int

    private let commandQueue = CommandRingBuffer(powerOfTwoCapacity: 512)
    private let telemetrySeqlock = TelemetrySeqlock()

    // Main/control-thread buffer retention pool so buffers remain alive until the RT thread swaps off them.
    private let retentionLock = NSLock()
    private var activeBuffers: [StripID: StereoPCMBuffer] = [:]
    private var retiredBuffers: [StereoPCMBuffer] = []

    // Real-time audio thread exclusive state (touched ONLY inside processAudio, either via AUHAL callback or offline test render)
    private var guitarState = RealTimeStripState()
    private var guideState = RealTimeStripState()

    private var masterTrimDB: Double = 0.0
    private var isMasterMuted: Bool = false
    private var masterSmoother = SampleRampSmoother(initialGain: 1.0)
    private var masterMeter = RealTimeStereoMeter()

    private var giveMeSpaceEnvelope: GiveMeSpaceEnvelope
    private var overloadLeftLatched: Bool = false
    private var overloadRightLatched: Bool = false
    private var maxLatchedPeakLinear: Float = 0.0
    private var totalRenderedFrames: UInt64 = 0

    public init(
        sampleRate: Int = AudioConstants.sampleRate,
        trimSmoothingSeconds: Double = AudioConstants.defaultTrimSmoothingSeconds
    ) {
        precondition(sampleRate == AudioConstants.sampleRate, "MixEngine operates strictly at 48,000 Hz")
        self.sampleRate = sampleRate
        self.trimSmoothingFrames = max(1, Int((trimSmoothingSeconds * Double(sampleRate)).rounded()))
        self.giveMeSpaceEnvelope = GiveMeSpaceEnvelope(
            offsetDB: AudioConstants.defaultGiveMeSpaceOffsetDB,
            attackSeconds: AudioConstants.defaultGiveMeSpaceAttackSeconds,
            releaseSeconds: AudioConstants.defaultGiveMeSpaceReleaseSeconds,
            sampleRate: Double(sampleRate)
        )
        publishCurrentTelemetry()
    }

    // MARK: - Control API (Main / Control Thread Safe)

    public func setSource(_ buffer: StereoPCMBuffer?, for strip: StripID, resetPlayhead: Bool = true) {
        retentionLock.lock()
        if let existing = activeBuffers[strip] {
            retiredBuffers.append(existing)
        }
        if let buffer {
            precondition(buffer.sampleRate == sampleRate, "Source buffer sample rate must match 48,000 Hz")
            activeBuffers[strip] = buffer
            _ = commandQueue.push(.setSource(strip: strip, view: buffer.rawView, resetPlayhead: resetPlayhead))
        } else {
            activeBuffers.removeValue(forKey: strip)
            _ = commandQueue.push(.clearSource(strip: strip))
        }
        reclaimUnusedRetiredBuffersLocked()
        retentionLock.unlock()
    }

    public func clearSource(for strip: StripID) {
        setSource(nil, for: strip)
    }

    public func play(_ strip: StripID) {
        _ = commandQueue.push(.setPlaying(strip: strip, isPlaying: true))
    }

    /// Stops playback on the chosen strip. By default resets playhead to frame 0 (standard transport Stop);
    /// pass `resetToStart: false` to pause in place. The other strip continues undisturbed.
    public func stop(_ strip: StripID, resetToStart: Bool = true) {
        _ = commandQueue.push(.stop(strip: strip, resetToStart: resetToStart))
    }

    /// Restarts the chosen strip from frame 0 without disturbing the other strip's sample position or gain.
    public func restart(_ strip: StripID, autoPlay: Bool = true) {
        _ = commandQueue.push(.restart(strip: strip, autoPlay: autoPlay))
    }

    public func setLooping(_ isLooping: Bool, for strip: StripID) {
        _ = commandQueue.push(.setLooping(strip: strip, isLooping: isLooping))
    }

    public func setStripTrimDB(_ db: Double, for strip: StripID, immediate: Bool = false) {
        let clamped = min(max(db, AudioConstants.minTrimDB), AudioConstants.maxTrimDB)
        _ = commandQueue.push(.setStripTrimDB(strip: strip, db: clamped, immediate: immediate))
    }

    public func setStripMuted(_ isMuted: Bool, for strip: StripID, immediate: Bool = false) {
        _ = commandQueue.push(.setStripMuted(strip: strip, isMuted: isMuted, immediate: immediate))
    }

    public func setMasterTrimDB(_ db: Double, immediate: Bool = false) {
        let clamped = min(max(db, AudioConstants.minTrimDB), AudioConstants.maxTrimDB)
        _ = commandQueue.push(.setMasterTrimDB(db: clamped, immediate: immediate))
    }

    public func setMasterMuted(_ isMuted: Bool, immediate: Bool = false) {
        _ = commandQueue.push(.setMasterMuted(isMuted: isMuted, immediate: immediate))
    }

    public func setGiveMeSpaceHeld(_ isHeld: Bool) {
        _ = commandQueue.push(.setGiveMeSpaceHeld(isHeld: isHeld))
    }

    /// Clears any held gesture (such as "Give me space") when the app or window loses focus,
    /// smoothly releasing Guide back to its saved fader level.
    public func handleFocusLost() {
        _ = commandQueue.push(.setGiveMeSpaceHeld(isHeld: false))
    }

    public func configureGiveMeSpace(
        offsetDB: Double? = nil,
        attackSeconds: Double? = nil,
        releaseSeconds: Double? = nil
    ) {
        _ = commandQueue.push(.configureGiveMeSpace(
            offsetDB: offsetDB,
            attackSeconds: attackSeconds,
            releaseSeconds: releaseSeconds
        ))
    }

    public func clearOverloadLatch() {
        _ = commandQueue.push(.clearOverloadLatch)
    }

    public func resetMeasurementWindows() {
        _ = commandQueue.push(.resetMeasurementWindows)
    }

    public func latestTelemetry() -> EngineTelemetrySnapshot {
        reclaimRetiredBuffersIfPossible()
        return telemetrySeqlock.readLatest()
    }

    private func reclaimRetiredBuffersIfPossible() {
        retentionLock.lock()
        reclaimUnusedRetiredBuffersLocked()
        retentionLock.unlock()
    }

    private func reclaimUnusedRetiredBuffersLocked() {
        guard !retiredBuffers.isEmpty else { return }
        let snap = telemetrySeqlock.readLatest()
        let inUseGuitar = snap.guitar.activeSourceID
        let inUseGuide = snap.guide.activeSourceID
        let activeGuitar = activeBuffers[.guitar]?.sourceID ?? 0
        let activeGuide = activeBuffers[.guide]?.sourceID ?? 0

        retiredBuffers.removeAll { candidate in
            let id = candidate.sourceID
            return id != inUseGuitar && id != inUseGuide && id != activeGuitar && id != activeGuide
        }
    }

    // MARK: - Offline Deterministic Test & Preview Rendering

    /// Synchronously renders `frameCount` stereo samples using the exact real-time callback loop.
    @discardableResult
    public func renderOffline(frameCount: Int) -> OfflineRenderResult {
        precondition(frameCount >= 0)
        if frameCount == 0 {
            drainPendingCommands()
            publishCurrentTelemetry()
            return OfflineRenderResult(left: [], right: [], snapshot: telemetrySeqlock.readLatest())
        }
        var outL = [Float](repeating: 0.0, count: frameCount)
        var outR = [Float](repeating: 0.0, count: frameCount)
        outL.withUnsafeMutableBufferPointer { lBuf in
            outR.withUnsafeMutableBufferPointer { rBuf in
                processAudio(
                    outputLeft: lBuf.baseAddress!,
                    outputRight: rBuf.baseAddress!,
                    frameCount: frameCount
                )
            }
        }
        return OfflineRenderResult(left: outL, right: outR, snapshot: telemetrySeqlock.readLatest())
    }

    /// Synchronously flushes queued commands without advancing the sample clock (helpful for deterministic setup).
    public func flushPendingCommands() {
        drainPendingCommands()
        publishCurrentTelemetry()
    }

    // MARK: - Real-Time Audio Callback Entry Point (Zero Alloc / Zero Lock / Zero I/O)

    @inline(__always)
    public func processAudio(
        outputLeft: UnsafeMutablePointer<Float>,
        outputRight: UnsafeMutablePointer<Float>,
        frameCount: Int
    ) {
        drainPendingCommands()

        guard frameCount > 0 else {
            publishCurrentTelemetry()
            return
        }

        for frame in 0..<frameCount {
            // 1. Sample Guitar strip (silent if empty or stopped)
            var gtrInL: Float = 0.0
            var gtrInR: Float = 0.0
            if guitarState.isPlaying,
               guitarState.source.frameCount > 0,
               let srcL = guitarState.source.left,
               let srcR = guitarState.source.right {
                if guitarState.playheadFrame < guitarState.source.frameCount {
                    let idx = guitarState.playheadFrame
                    gtrInL = srcL[idx]
                    gtrInR = srcR[idx]
                    guitarState.playheadFrame &+= 1
                    if guitarState.playheadFrame >= guitarState.source.frameCount {
                        if guitarState.isLooping {
                            guitarState.playheadFrame = 0
                        } else {
                            guitarState.isPlaying = false
                        }
                    }
                } else {
                    guitarState.isPlaying = false
                }
            }
            let gtrGain = guitarState.smoother.nextSample()
            let gtrOutL = gtrInL * gtrGain
            let gtrOutR = gtrInR * gtrGain
            guitarState.meter.observe(left: gtrOutL, right: gtrOutR)

            // 2. Sample Guide strip (silent if empty or stopped) + Give Me Space offset
            var gdeInL: Float = 0.0
            var gdeInR: Float = 0.0
            if guideState.isPlaying,
               guideState.source.frameCount > 0,
               let srcL = guideState.source.left,
               let srcR = guideState.source.right {
                if guideState.playheadFrame < guideState.source.frameCount {
                    let idx = guideState.playheadFrame
                    gdeInL = srcL[idx]
                    gdeInR = srcR[idx]
                    guideState.playheadFrame &+= 1
                    if guideState.playheadFrame >= guideState.source.frameCount {
                        if guideState.isLooping {
                            guideState.playheadFrame = 0
                        } else {
                            guideState.isPlaying = false
                        }
                    }
                } else {
                    guideState.isPlaying = false
                }
            }
            let gdeBaseGain = guideState.smoother.nextSample()
            let spaceGain = giveMeSpaceEnvelope.nextSample()
            let gdeEffectiveGain = gdeBaseGain * spaceGain
            let gdeOutL = gdeInL * gdeEffectiveGain
            let gdeOutR = gdeInR * gdeEffectiveGain
            guideState.meter.observe(left: gdeOutL, right: gdeOutR)

            // 3. Master sum & smoothed master trim/mute
            let mstGain = masterSmoother.nextSample()
            let rawSumL = (gtrOutL + gdeOutL) * mstGain
            let rawSumR = (gtrOutR + gdeOutR) * mstGain

            // 4. Measure stereo sum & latch overload BEFORE any clipping protection
            let safeRawL = rawSumL.isFinite ? rawSumL : 0.0
            let safeRawR = rawSumR.isFinite ? rawSumR : 0.0
            masterMeter.observe(left: safeRawL, right: safeRawR)

            let absL = abs(safeRawL)
            let absR = abs(safeRawR)
            if absL >= 1.0 {
                overloadLeftLatched = true
            }
            if absR >= 1.0 {
                overloadRightLatched = true
            }
            let peakLR = max(absL, absR)
            if peakLR >= 1.0 && peakLR > maxLatchedPeakLinear {
                maxLatchedPeakLinear = peakLR
            }

            // 5. Linear pass-through below full scale (preserving dynamics completely);
            //    hard boundary clamp at +/- 1.0 only to protect downstream Core Audio float stream.
            outputLeft[frame] = min(max(safeRawL, -1.0), 1.0)
            outputRight[frame] = min(max(safeRawR, -1.0), 1.0)
        }

        totalRenderedFrames &+= UInt64(frameCount)
        publishCurrentTelemetry()
    }

    @inline(__always)
    private func drainPendingCommands() {
        while let cmd = commandQueue.pop() {
            applyCommand(cmd)
        }
    }

    @inline(__always)
    private func applyCommand(_ cmd: EngineCommand) {
        switch cmd {
        case .setSource(let strip, let view, let resetPlayhead):
            withStrip(strip) { state in
                state.source = view
                if resetPlayhead || state.playheadFrame >= view.frameCount {
                    state.playheadFrame = 0
                }
            }

        case .clearSource(let strip):
            withStrip(strip) { state in
                state.source = .empty
                state.playheadFrame = 0
                state.isPlaying = false
            }

        case .setPlaying(let strip, let isPlaying):
            withStrip(strip) { state in
                guard state.source.frameCount > 0 else {
                    state.isPlaying = false
                    return
                }
                if isPlaying && state.playheadFrame >= state.source.frameCount {
                    state.playheadFrame = 0
                }
                state.isPlaying = isPlaying
            }

        case .stop(let strip, let resetToStart):
            withStrip(strip) { state in
                state.isPlaying = false
                if resetToStart {
                    state.playheadFrame = 0
                }
            }

        case .restart(let strip, let autoPlay):
            withStrip(strip) { state in
                state.playheadFrame = 0
                if autoPlay && state.source.frameCount > 0 {
                    state.isPlaying = true
                }
            }

        case .setLooping(let strip, let isLooping):
            withStrip(strip) { state in
                state.isLooping = isLooping
            }

        case .setStripTrimDB(let strip, let db, let immediate):
            let ramp = immediate ? 0 : trimSmoothingFrames
            withStrip(strip) { state in
                state.trimDB = db
                state.updateTargetGain(rampFrames: ramp)
            }

        case .setStripMuted(let strip, let isMuted, let immediate):
            let ramp = immediate ? 0 : trimSmoothingFrames
            withStrip(strip) { state in
                state.isMuted = isMuted
                state.updateTargetGain(rampFrames: ramp)
            }

        case .setMasterTrimDB(let db, let immediate):
            masterTrimDB = db
            let target = isMasterMuted ? 0.0 : DSPMath.dbToLinear(masterTrimDB)
            masterSmoother.setTarget(target, rampFrames: immediate ? 0 : trimSmoothingFrames)

        case .setMasterMuted(let isMuted, let immediate):
            isMasterMuted = isMuted
            let target = isMasterMuted ? 0.0 : DSPMath.dbToLinear(masterTrimDB)
            masterSmoother.setTarget(target, rampFrames: immediate ? 0 : trimSmoothingFrames)

        case .setGiveMeSpaceHeld(let isHeld):
            giveMeSpaceEnvelope.setHeld(isHeld)

        case .configureGiveMeSpace(let offsetDB, let attackSeconds, let releaseSeconds):
            giveMeSpaceEnvelope.updateParameters(
                offsetDB: offsetDB,
                attackSeconds: attackSeconds,
                releaseSeconds: releaseSeconds
            )

        case .clearOverloadLatch:
            overloadLeftLatched = false
            overloadRightLatched = false
            maxLatchedPeakLinear = 0.0

        case .resetMeasurementWindows:
            guitarState.meter.resetWindow()
            guideState.meter.resetWindow()
            masterMeter.resetWindow()
        }
    }

    @inline(__always)
    private func withStrip(_ strip: StripID, _ body: (inout RealTimeStripState) -> Void) {
        switch strip {
        case .guitar:
            body(&guitarState)
        case .guide:
            body(&guideState)
        }
    }

    @inline(__always)
    private func publishCurrentTelemetry() {
        var snap = EngineTelemetrySnapshot()
        snap.guitar = guitarState.buildTelemetry(extraGainFactor: 1.0)
        snap.guide = guideState.buildTelemetry(extraGainFactor: Float(giveMeSpaceEnvelope.currentLinearGain))
        snap.masterTrimDB = masterTrimDB
        snap.isMasterMuted = isMasterMuted
        snap.masterCurrentGain = Float(masterSmoother.currentGain)
        snap.masterBallisticMeter = masterMeter.ballisticReading
        snap.masterWindowMeter = masterMeter.windowReading
        snap.overloadLeftLatched = overloadLeftLatched
        snap.overloadRightLatched = overloadRightLatched
        snap.maxLatchedPeakLinear = maxLatchedPeakLinear
        snap.isGiveMeSpaceHeld = giveMeSpaceEnvelope.isHeld
        snap.giveMeSpaceTargetOffsetDB = giveMeSpaceEnvelope.offsetDB
        snap.giveMeSpaceCurrentOffsetDB = giveMeSpaceEnvelope.currentOffsetDB
        snap.giveMeSpaceAttackSeconds = giveMeSpaceEnvelope.attackSeconds
        snap.giveMeSpaceReleaseSeconds = giveMeSpaceEnvelope.releaseSeconds
        snap.totalRenderedFrames = totalRenderedFrames
        telemetrySeqlock.publish(snap)
    }
}
