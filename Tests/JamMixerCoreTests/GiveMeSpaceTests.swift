import Foundation
import Testing
@testable import JamMixerCore

@Suite("Give Me Space Gesture & Focus Loss Behavior")
struct GiveMeSpaceTests {
    @Test("Full 500 ms press to -12 dB and 1.0 s release recover saved level while keeping fader intact")
    func fullPressAndFullReleaseHitExactTargets() {
        let engine = MixEngine()
        let guideBuffer = StereoPCMBuffer(
            left: [Float](repeating: 0.5, count: 96_000),
            right: [Float](repeating: 0.5, count: 96_000),
            label: "SteadyGuide"
        )
        let savedGuideTrimDB = -3.0
        engine.setSource(guideBuffer, for: .guide)
        engine.setStripTrimDB(savedGuideTrimDB, for: .guide, immediate: true)
        engine.play(.guide)

        engine.setGiveMeSpaceHeld(true)

        // Halfway down (250 ms = 12,000 frames) -> -6.0 dB offset
        _ = engine.renderOffline(frameCount: 12_000)
        #expect(abs(engine.latestTelemetry().giveMeSpaceCurrentOffsetDB - (-6.0)) <= 0.01)

        // Full hold (500 ms = 24,000 frames total) -> exact -12.0 dB offset
        _ = engine.renderOffline(frameCount: 12_000)
        let heldSnap = engine.latestTelemetry()
        #expect(abs(heldSnap.giveMeSpaceCurrentOffsetDB - (-12.0)) <= 1e-6)
        #expect(abs(heldSnap.guide.trimDB - savedGuideTrimDB) <= 1e-9)
        #expect(!heldSnap.guide.isMuted)
        #expect(abs(heldSnap.guide.currentEffectiveGain - Float(DSPMath.dbToLinear(savedGuideTrimDB - 12.0))) <= 1e-5)

        // Release -> 1.0 s (48,000 frames) back to 0.0 dB offset
        engine.setGiveMeSpaceHeld(false)
        _ = engine.renderOffline(frameCount: 24_000)
        #expect(abs(engine.latestTelemetry().giveMeSpaceCurrentOffsetDB - (-6.0)) <= 0.01)

        let endRelease = engine.renderOffline(frameCount: 24_000)
        let releasedSnap = engine.latestTelemetry()
        #expect(abs(releasedSnap.giveMeSpaceCurrentOffsetDB) <= 1e-9)
        #expect(abs(releasedSnap.guide.trimDB - savedGuideTrimDB) <= 1e-9)
        #expect(abs((endRelease.left.last ?? 0.0) - (0.5 * Float(DSPMath.dbToLinear(savedGuideTrimDB)))) <= 1e-6)
    }

    @Test("Press, release early, press again, and lose focus ramps continuously back to saved level with Guitar unchanged")
    func pressReleaseEarlyPressAgainAndLoseFocus() {
        let totalFrames = 60_000
        let guitarLeft = (0..<totalFrames).map { idx -> Float in
            Float(0.45 * sin(2.0 * Double.pi * 220.0 * Double(idx) / 48_000.0))
        }
        let guitarBuffer = StereoPCMBuffer(
            left: guitarLeft,
            right: [Float](repeating: 0.0, count: totalFrames),
            label: "LeftGuitar"
        )
        let guideBuffer = StereoPCMBuffer(
            left: [Float](repeating: 0.0, count: totalFrames),
            right: [Float](repeating: 0.5, count: totalFrames),
            label: "RightConstGuide"
        )

        let savedGuideDB = -4.0
        let savedGuideLinear = Float(DSPMath.dbToLinear(savedGuideDB))

        let engineA = MixEngine()
        engineA.setSource(guitarBuffer, for: .guitar)
        engineA.setSource(guideBuffer, for: .guide)
        engineA.setStripTrimDB(-1.0, for: .guitar, immediate: true)
        engineA.setStripTrimDB(savedGuideDB, for: .guide, immediate: true)
        engineA.play(.guitar)
        engineA.play(.guide)

        let engineB = MixEngine()
        engineB.setSource(guitarBuffer, for: .guitar)
        engineB.setSource(guideBuffer, for: .guide)
        engineB.setStripTrimDB(-1.0, for: .guitar, immediate: true)
        engineB.setStripTrimDB(savedGuideDB, for: .guide, immediate: true)
        engineB.play(.guitar)
        engineB.play(.guide)

        var allLeftA: [Float] = []
        var allRightA: [Float] = []

        func stepA(_ count: Int) -> [Float] {
            let res = engineA.renderOffline(frameCount: count)
            allLeftA.append(contentsOf: res.left)
            allRightA.append(contentsOf: res.right)
            return res.right
        }

        let steadyBefore = stepA(1_200)
        let expectedBaseSample = 0.5 * savedGuideLinear
        #expect(abs(steadyBefore.last! - expectedBaseSample) <= 1e-6)

        // 1. Press Give Me Space for 200 ms (9,600 frames -> -4.8 dB)
        engineA.setGiveMeSpaceHeld(true)
        let phase1 = stepA(9_600)
        #expect(abs(engineA.latestTelemetry().giveMeSpaceCurrentOffsetDB - (-4.8)) <= 0.02)
        for i in 1..<phase1.count {
            #expect(phase1[i] <= phase1[i - 1] + 1e-7)
        }

        // 2. Release early for 250 ms (12,000 frames -> recovers +3.0 dB to -1.8 dB)
        engineA.setGiveMeSpaceHeld(false)
        let phase2 = stepA(12_000)
        #expect(abs(engineA.latestTelemetry().giveMeSpaceCurrentOffsetDB - (-1.8)) <= 0.02)
        for i in 1..<phase2.count {
            #expect(phase2[i] >= phase2[i - 1] - 1e-7)
        }

        // 3. Press again before recovery finishes, hold for 150 ms (7,200 frames -> -5.4 dB)
        engineA.setGiveMeSpaceHeld(true)
        let phase3 = stepA(7_200)
        #expect(abs(engineA.latestTelemetry().giveMeSpaceCurrentOffsetDB - (-5.4)) <= 0.02)
        for i in 1..<phase3.count {
            #expect(phase3[i] <= phase3[i - 1] + 1e-7)
        }

        // 4. Lose focus while held -> clears hold and glides back to saved level
        engineA.handleFocusLost()
        let remaining = totalFrames - allRightA.count
        let phase4 = stepA(remaining)
        for i in 1..<phase4.count {
            #expect(phase4[i] >= phase4[i - 1] - 1e-7)
        }

        let finalSnap = engineA.latestTelemetry()
        #expect(!finalSnap.isGiveMeSpaceHeld)
        #expect(abs(finalSnap.giveMeSpaceCurrentOffsetDB) <= 1e-9)
        #expect(abs(finalSnap.guide.trimDB - savedGuideDB) <= 1e-9)
        #expect(abs(allRightA.last! - expectedBaseSample) <= 1e-6)

        // Zero step jumps across every reversal boundary
        var maxSampleDelta: Float = 0.0
        for i in 1..<allRightA.count {
            maxSampleDelta = max(maxSampleDelta, abs(allRightA[i] - allRightA[i - 1]))
        }
        #expect(maxSampleDelta < 0.0002)

        // Guitar output is bit-for-bit identical to untouched control run
        let controlRender = engineB.renderOffline(frameCount: totalFrames)
        #expect(allLeftA == controlRender.left)
    }

    @Test("Muted Guide stays muted throughout Give Me Space holds, releases, and focus loss")
    func mutedGuideStaysMuted() {
        let engine = MixEngine()
        let guideBuffer = StereoPCMBuffer(
            left: [Float](repeating: 0.85, count: 48_000),
            right: [Float](repeating: -0.85, count: 48_000),
            label: "LoudGuide"
        )
        engine.setSource(guideBuffer, for: .guide)
        engine.setStripTrimDB(0.0, for: .guide, immediate: true)
        engine.setStripMuted(true, for: .guide, immediate: true)
        engine.play(.guide)

        engine.setGiveMeSpaceHeld(true)
        let r1 = engine.renderOffline(frameCount: 12_000)
        engine.setGiveMeSpaceHeld(false)
        let r2 = engine.renderOffline(frameCount: 8_000)
        engine.setGiveMeSpaceHeld(true)
        let r3 = engine.renderOffline(frameCount: 6_000)
        engine.handleFocusLost()
        let r4 = engine.renderOffline(frameCount: 24_000)

        for block in [r1, r2, r3, r4] {
            #expect(block.left.allSatisfy { $0 == 0.0 })
            #expect(block.right.allSatisfy { $0 == 0.0 })
        }

        let snap = engine.latestTelemetry()
        #expect(snap.guide.isMuted)
        #expect(snap.guide.currentEffectiveGain == 0.0)
    }
}
