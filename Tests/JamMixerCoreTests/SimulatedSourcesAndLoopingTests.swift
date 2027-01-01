import Foundation
import Testing
@testable import JamMixerCore

@Suite("Simulated 48 kHz Inputs & Loop Boundary Accuracy")
struct SimulatedSourcesAndLoopingTests {
    @Test("All built-in simulated sources generate finite 48 kHz stereo buffers with expected channel isolation and peak levels")
    func simulatedSourcesMatchExpectedSpecs() {
        for kind in SimulatedSourceKind.allCases {
            let buf = SimulatedAudioSource.makeBuffer(kind: kind)
            #expect(buf.sampleRate == 48_000)
            #expect(buf.frameCount >= 48_000)

            var maxL: Float = 0.0
            var maxR: Float = 0.0
            for i in 0..<buf.frameCount {
                let l = buf.leftSample(at: i)
                let r = buf.rightSample(at: i)
                #expect(l.isFinite)
                #expect(r.isFinite)
                maxL = max(maxL, abs(l))
                maxR = max(maxR, abs(r))
            }

            switch kind {
            case .leftOnlyToneMinus12dB:
                #expect(maxL > 0.20 && maxL < 0.30)
                #expect(maxR == 0.0)
            case .rightOnlyToneMinus12dB:
                #expect(maxL == 0.0)
                #expect(maxR > 0.20 && maxR < 0.30)
            case .stereoSineMinus18dB:
                let expectedAmp = Float(DSPMath.dbToLinear(-18.0))
                #expect(abs(maxL - expectedAmp) <= 1e-4)
                #expect(abs(maxR - expectedAmp) <= 1e-4)
            case .guitarArpeggio, .guideHarmonicPad:
                #expect(maxL > 0.15 && maxL <= 0.55)
                #expect(maxR > 0.15 && maxR <= 0.55)
            }
        }
    }

    @Test("One-shot strip stops cleanly at EOF while looping strip wraps seamlessly")
    func oneShotStripStopsAtEndWhileLoopingStripContinues() {
        let oneShotGuitar = StereoPCMBuffer(
            left: [Float](repeating: 0.25, count: 300),
            right: [Float](repeating: 0.25, count: 300),
            label: "ShortOneShot"
        )
        let loopingGuide = StereoPCMBuffer(
            left: (0..<200).map { Float($0 + 1) / 1000.0 },
            right: (0..<200).map { Float($0 + 1) / 1000.0 },
            label: "ShortLoop"
        )

        let engine = MixEngine()
        engine.setSource(oneShotGuitar, for: .guitar)
        engine.setLooping(false, for: .guitar)
        engine.setSource(loopingGuide, for: .guide)
        engine.setLooping(true, for: .guide)
        engine.play(.guitar)
        engine.play(.guide)

        let res = engine.renderOffline(frameCount: 500)
        let snap = engine.latestTelemetry()

        // Guitar played frames 0..<300, then stopped automatically
        #expect(!snap.guitar.isPlaying)
        // Guide wrapped twice (500 % 200 == 100) and is still playing
        #expect(snap.guide.isPlaying)
        #expect(snap.guide.playheadFrame == 100)

        // Frame 299 had both (0.25 + 100/1000 = 0.35); Frame 300 has only Guide (101/1000 = 0.101)
        #expect(abs(res.left[299] - 0.35) <= 1e-6)
        #expect(abs(res.left[300] - 0.101) <= 1e-6)
        #expect(abs(res.left[499] - 0.100) <= 1e-6)
    }
}
