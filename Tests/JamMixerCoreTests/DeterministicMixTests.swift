import Foundation
import Testing
@testable import JamMixerCore

@Suite("Deterministic Stereo Mixing & Pre-Protection Metering")
struct DeterministicMixTests {
    @Test("Left-only Guitar and Right-only Guide sums, gains, and meters match across callback sizes")
    func leftOnlyAndRightOnlyDeterministicMixMatchesAcrossCallbackSizes() {
        let totalFrames = 2048
        var gtrLeft = [Float](repeating: 0.0, count: totalFrames)
        let gtrRight = [Float](repeating: 0.0, count: totalFrames)

        let gdeLeft = [Float](repeating: 0.0, count: totalFrames)
        var gdeRight = [Float](repeating: 0.0, count: totalFrames)

        for i in 0..<totalFrames {
            let phase = 2.0 * Double.pi * Double(i) / 128.0
            gtrLeft[i] = Float(0.35 * sin(phase) + 0.10)
            gdeRight[i] = Float(0.45 * cos(phase * 1.5) - 0.05)
        }

        let guitarBuffer = StereoPCMBuffer(left: gtrLeft, right: gtrRight, label: "LeftOnlyGuitar")
        let guideBuffer = StereoPCMBuffer(left: gdeLeft, right: gdeRight, label: "RightOnlyGuide")

        let guitarTrimDB = -6.0
        let guideTrimDB = 3.0
        let masterTrimDB = -2.0

        let expectedGuitarGain = Float(DSPMath.dbToLinear(guitarTrimDB))
        let expectedGuideGain = Float(DSPMath.dbToLinear(guideTrimDB))
        let expectedMasterGain = Float(DSPMath.dbToLinear(masterTrimDB))

        let callbackSizes = [1, 7, 37, 64, 128, 256, 512, 1024, 2048]
        var referenceLeft: [Float]?
        var referenceRight: [Float]?
        var referenceSnapshot: EngineTelemetrySnapshot?

        for chunkSize in callbackSizes {
            let engine = MixEngine()
            engine.setSource(guitarBuffer, for: .guitar)
            engine.setSource(guideBuffer, for: .guide)
            engine.setStripTrimDB(guitarTrimDB, for: .guitar, immediate: true)
            engine.setStripTrimDB(guideTrimDB, for: .guide, immediate: true)
            engine.setMasterTrimDB(masterTrimDB, immediate: true)
            engine.play(.guitar)
            engine.play(.guide)

            var collectedLeft: [Float] = []
            var collectedRight: [Float] = []
            collectedLeft.reserveCapacity(totalFrames)
            collectedRight.reserveCapacity(totalFrames)

            var rendered = 0
            while rendered < totalFrames {
                let block = min(chunkSize, totalFrames - rendered)
                let res = engine.renderOffline(frameCount: block)
                collectedLeft.append(contentsOf: res.left)
                collectedRight.append(contentsOf: res.right)
                rendered += block
            }

            let snap = engine.latestTelemetry()

            for i in 0..<totalFrames {
                let expectedL = gtrLeft[i] * expectedGuitarGain * expectedMasterGain
                let expectedR = gdeRight[i] * expectedGuideGain * expectedMasterGain
                #expect(abs(collectedLeft[i] - expectedL) <= 1e-6)
                #expect(abs(collectedRight[i] - expectedR) <= 1e-6)
            }

            // Channel isolation on strip meters
            #expect(snap.guitar.windowMeter.peakRight == 0.0)
            #expect(snap.guitar.windowMeter.rmsRight == 0.0)
            #expect(snap.guitar.windowMeter.peakLeft > 0.0)

            #expect(snap.guide.windowMeter.peakLeft == 0.0)
            #expect(snap.guide.windowMeter.rmsLeft == 0.0)
            #expect(snap.guide.windowMeter.peakRight > 0.0)

            #expect(!snap.isOverloadLatched)
            #expect(!snap.overloadLeftLatched)
            #expect(!snap.overloadRightLatched)

            if let refL = referenceLeft, let refR = referenceRight, let refSnap = referenceSnapshot {
                #expect(collectedLeft == refL)
                #expect(collectedRight == refR)
                #expect(abs(snap.masterWindowMeter.rmsLeft - refSnap.masterWindowMeter.rmsLeft) <= 1e-6)
                #expect(abs(snap.masterWindowMeter.rmsRight - refSnap.masterWindowMeter.rmsRight) <= 1e-6)
                #expect(abs(snap.masterWindowMeter.peakLeft - refSnap.masterWindowMeter.peakLeft) <= 1e-6)
                #expect(abs(snap.masterWindowMeter.peakRight - refSnap.masterWindowMeter.peakRight) <= 1e-6)
                #expect(abs(snap.masterBallisticMeter.rmsLeft - refSnap.masterBallisticMeter.rmsLeft) <= 1e-6)
                #expect(abs(snap.masterBallisticMeter.peakRight - refSnap.masterBallisticMeter.peakRight) <= 1e-6)
            } else {
                referenceLeft = collectedLeft
                referenceRight = collectedRight
                referenceSnapshot = snap
            }
        }
    }

    @Test("Pre-protection overload latch and peak are measured before safety clamp across callback sizes")
    func preProtectionOverloadLatchAndPeakMeasuredBeforeSafetyClamp() {
        let frames = 512
        let gtr = StereoPCMBuffer(
            left: [Float](repeating: 0.80, count: frames),
            right: [Float](repeating: 0.25, count: frames),
            label: "HotGuitarL"
        )
        let gde = StereoPCMBuffer(
            left: [Float](repeating: 0.70, count: frames),
            right: [Float](repeating: 0.15, count: frames),
            label: "HotGuideL"
        )

        for chunkSize in [1, 19, 64, 256, 512] {
            let engine = MixEngine()
            engine.setSource(gtr, for: .guitar)
            engine.setSource(gde, for: .guide)
            engine.play(.guitar)
            engine.play(.guide)

            var outL: [Float] = []
            var outR: [Float] = []
            var done = 0
            while done < frames {
                let n = min(chunkSize, frames - done)
                let res = engine.renderOffline(frameCount: n)
                outL.append(contentsOf: res.left)
                outR.append(contentsOf: res.right)
                done += n
            }

            let snap = engine.latestTelemetry()
            #expect(snap.overloadLeftLatched)
            #expect(!snap.overloadRightLatched)
            #expect(snap.isOverloadLatched)
            #expect(abs(snap.maxLatchedPeakLinear - 1.50) <= 1e-5)
            #expect(abs(snap.masterWindowMeter.peakLeft - 1.50) <= 1e-5)
            #expect(abs(snap.masterWindowMeter.peakRight - 0.40) <= 1e-5)

            #expect(outL.allSatisfy { abs($0 - 1.0) <= 1e-6 })
            #expect(outR.allSatisfy { abs($0 - 0.40) <= 1e-6 })

            // Stopping both sources leaves overload latched until explicitly cleared
            engine.stop(.guitar)
            engine.stop(.guide)
            _ = engine.renderOffline(frameCount: 256)
            #expect(engine.latestTelemetry().isOverloadLatched)

            engine.clearOverloadLatch()
            engine.flushPendingCommands()
            #expect(!engine.latestTelemetry().isOverloadLatched)
            #expect(engine.latestTelemetry().maxLatchedPeakLinear == 0.0)
        }
    }
}
