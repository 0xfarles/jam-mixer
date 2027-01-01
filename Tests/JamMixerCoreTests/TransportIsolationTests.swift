import Foundation
import Testing
@testable import JamMixerCore

@Suite("Independent Strip Transport & Mute Isolation")
struct TransportIsolationTests {
    @Test("Mute, stop, or restart Guitar leaves Guide gain and sample position undisturbed")
    func muteStopOrRestartGuitarLeavesGuideUndisturbed() {
        let gtrFrames = 2400
        let gdeFrames = 3000

        let guitarBuffer = StereoPCMBuffer(
            left: (0..<gtrFrames).map { Float($0 + 1) / 4000.0 },
            right: (0..<gtrFrames).map { Float($0 + 1) / 8000.0 },
            label: "IndexedGuitar"
        )
        let guideBuffer = StereoPCMBuffer(
            left: (0..<gdeFrames).map { Float($0 + 1) / 6000.0 },
            right: (0..<gdeFrames).map { Float($0 + 1) / 5000.0 },
            label: "IndexedGuide"
        )

        let refEngine = MixEngine()
        refEngine.setSource(guideBuffer, for: .guide)
        refEngine.setStripTrimDB(-3.0, for: .guide, immediate: true)
        refEngine.play(.guide)
        let refRender = refEngine.renderOffline(frameCount: 2000)

        let engine = MixEngine()
        engine.setSource(guitarBuffer, for: .guitar)
        engine.setSource(guideBuffer, for: .guide)
        engine.setStripTrimDB(-3.0, for: .guide, immediate: true)
        engine.play(.guitar)
        engine.play(.guide)

        var outL: [Float] = []
        var outR: [Float] = []

        func advance(_ n: Int) {
            let r = engine.renderOffline(frameCount: n)
            outL.append(contentsOf: r.left)
            outR.append(contentsOf: r.right)
        }

        advance(200)
        #expect(engine.latestTelemetry().guide.playheadFrame == 200)

        engine.setStripMuted(true, for: .guitar)
        advance(550) // total 750
        #expect(engine.latestTelemetry().guide.playheadFrame == 750)
        #expect(abs(engine.latestTelemetry().guide.currentEffectiveGain - Float(DSPMath.dbToLinear(-3.0))) <= 1e-6)

        engine.setStripMuted(false, for: .guitar)
        advance(350) // total 1100
        #expect(engine.latestTelemetry().guide.playheadFrame == 1100)
        engine.restart(.guitar)
        advance(350) // total 1450
        #expect(engine.latestTelemetry().guitar.playheadFrame == 350)
        #expect(engine.latestTelemetry().guide.playheadFrame == 1450)

        engine.stop(.guitar)
        advance(550) // total 2000
        #expect(!engine.latestTelemetry().guitar.isPlaying)
        #expect(engine.latestTelemetry().guitar.playheadFrame == 0)
        #expect(engine.latestTelemetry().guide.playheadFrame == 2000)

        for idx in 1450..<2000 {
            #expect(abs(outL[idx] - refRender.left[idx]) <= 1e-6)
            #expect(abs(outR[idx] - refRender.right[idx]) <= 1e-6)
        }
    }

    @Test("Mute, stop, or restart Guide leaves Guitar gain and sample position undisturbed")
    func muteStopOrRestartGuideLeavesGuitarUndisturbed() {
        let gtrFrames = 2500
        let gdeFrames = 1800

        let guitarBuffer = StereoPCMBuffer(
            left: (0..<gtrFrames).map { Float($0 + 1) / 5000.0 },
            right: (0..<gtrFrames).map { Float($0 + 1) / 7000.0 },
            label: "IndexedGuitar"
        )
        let guideBuffer = StereoPCMBuffer(
            left: [Float](repeating: 0.25, count: gdeFrames),
            right: [Float](repeating: 0.25, count: gdeFrames),
            label: "ConstGuide"
        )

        let refEngine = MixEngine()
        refEngine.setSource(guitarBuffer, for: .guitar)
        refEngine.setStripTrimDB(-1.5, for: .guitar, immediate: true)
        refEngine.play(.guitar)
        let refRender = refEngine.renderOffline(frameCount: 1600)

        let engine = MixEngine()
        engine.setSource(guitarBuffer, for: .guitar)
        engine.setSource(guideBuffer, for: .guide)
        engine.setStripTrimDB(-1.5, for: .guitar, immediate: true)
        engine.play(.guitar)
        engine.play(.guide)

        _ = engine.renderOffline(frameCount: 300)
        engine.setStripMuted(true, for: .guide)
        _ = engine.renderOffline(frameCount: 500)
        engine.restart(.guide)
        _ = engine.renderOffline(frameCount: 200)
        engine.stop(.guide)
        let tail = engine.renderOffline(frameCount: 600)

        let snap = engine.latestTelemetry()
        #expect(snap.guitar.playheadFrame == 1600)
        #expect(abs(snap.guitar.currentEffectiveGain - Float(DSPMath.dbToLinear(-1.5))) <= 1e-6)

        for offset in 0..<600 {
            #expect(abs(tail.left[offset] - refRender.left[1000 + offset]) <= 1e-6)
            #expect(abs(tail.right[offset] - refRender.right[1000 + offset]) <= 1e-6)
        }
    }

    @Test("Both strips muted and Master muted yield exact digital silence after ramps")
    func bothMutedAndMasterMutedYieldExactDigitalSilenceAfterRamps() {
        let gtr = StereoPCMBuffer(
            left: [Float](repeating: 0.6, count: 4000),
            right: [Float](repeating: -0.4, count: 4000),
            label: "Guitar"
        )
        let gde = StereoPCMBuffer(
            left: [Float](repeating: -0.3, count: 4000),
            right: [Float](repeating: 0.5, count: 4000),
            label: "Guide"
        )

        let engine = MixEngine(sampleRate: 48_000, trimSmoothingSeconds: 0.010) // 480 frames ramp
        engine.setSource(gtr, for: .guitar)
        engine.setSource(gde, for: .guide)
        engine.play(.guitar)
        engine.play(.guide)

        let initial = engine.renderOffline(frameCount: 100)
        #expect(initial.left.allSatisfy { abs($0 - 0.3) <= 1e-6 })

        engine.setStripMuted(true, for: .guitar)
        engine.setStripMuted(true, for: .guide)

        let mutedBlock = engine.renderOffline(frameCount: 1000)
        #expect(abs(mutedBlock.left[0]) > 0.29)
        #expect(abs(mutedBlock.left[240]) < 0.16)

        for idx in 480..<1000 {
            #expect(mutedBlock.left[idx] == 0.0)
            #expect(mutedBlock.right[idx] == 0.0)
        }

        engine.setStripMuted(false, for: .guitar)
        engine.setStripMuted(false, for: .guide)
        let recovered = engine.renderOffline(frameCount: 600)
        #expect(abs(recovered.left[599] - 0.3) <= 1e-6)

        engine.setMasterMuted(true)
        let masterMuted = engine.renderOffline(frameCount: 700)
        for idx in 480..<700 {
            #expect(masterMuted.left[idx] == 0.0)
            #expect(masterMuted.right[idx] == 0.0)
        }
    }
}
