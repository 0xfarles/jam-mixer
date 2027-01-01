import Foundation
import Testing
@testable import JamMixerCore

private final class MockAudioOutputBackend: AudioOutputBackend {
    var devices: [AudioOutputDeviceDescriptor]
    private(set) var isRunningHardwareOutput: Bool = false
    private(set) var activeDeviceUID: String?
    private(set) var startHistory: [String] = []
    private var disconnectHandler: (@Sendable (String) -> Void)?

    init(devices: [AudioOutputDeviceDescriptor]) {
        self.devices = devices
    }

    func availableOutputDevices() -> [AudioOutputDeviceDescriptor] {
        devices
    }

    func startOutput(
        deviceUID: String,
        engine: MixEngine,
        onUnexpectedDisconnect: @escaping @Sendable (String) -> Void
    ) throws {
        startHistory.append(deviceUID)
        guard let dev = devices.first(where: { $0.uid == deviceUID }) else {
            throw AudioOutputError.deviceNotFound(uid: deviceUID)
        }
        guard dev.isAlive else {
            throw AudioOutputError.deviceNotAlive(name: dev.name)
        }
        guard dev.outputChannelCount >= 2 else {
            throw AudioOutputError.insufficientOutputChannels(name: dev.name, found: dev.outputChannelCount)
        }
        guard abs(dev.nominalSampleRate - 48_000.0) <= 0.5 else {
            throw AudioOutputError.sampleRateMismatch(name: dev.name, foundHz: dev.nominalSampleRate, requiredHz: 48_000)
        }

        isRunningHardwareOutput = true
        activeDeviceUID = deviceUID
        disconnectHandler = onUnexpectedDisconnect
    }

    func stopOutput() {
        isRunningHardwareOutput = false
        activeDeviceUID = nil
        disconnectHandler = nil
    }

    func simulateUnplug(reason: String = "Device 'BlackHole 2ch' disconnected. Output disarmed; no fallback speaker substituted.") {
        if let activeUID = activeDeviceUID {
            devices.removeAll { $0.uid == activeUID }
        }
        let cb = disconnectHandler
        cb?(reason)
    }
}

@Suite("WAV Format Validation, Device Routing Safety & Local Fixtures")
struct ValidationAndDeviceTests {
    @Test("Valid 48 kHz stereo WAV round-trip and strict rejection of missing, non-48k, mono, or corrupt files")
    func validWavRoundTripAndStrictRejection() throws {
        let validL: [Float] = [0.0, 0.25, -0.5, 0.75]
        let validR: [Float] = [-0.25, 0.5, -0.75, 0.125]
        let validData = WavFileLoader.encode16BitWAVData(interleavedChannels: [validL, validR], sampleRate: 48_000)
        let decoded = try WavFileLoader.load(data: validData, label: "valid.wav")
        #expect(decoded.frameCount == 4)
        #expect(decoded.sampleRate == 48_000)
        #expect(abs(decoded.leftSample(at: 1) - 0.25) <= 1.0 / 32768.0)
        #expect(abs(decoded.rightSample(at: 2) - (-0.75)) <= 1.0 / 32768.0)

        let missingURL = URL(fileURLWithPath: "/tmp/jam_mixer_nonexistent_\(UUID().uuidString).wav")
        #expect(throws: WavLoadError.fileNotFound(path: missingURL.path)) {
            _ = try WavFileLoader.load(url: missingURL)
        }

        let badRateData = WavFileLoader.encode16BitWAVData(interleavedChannels: [validL, validR], sampleRate: 44_100)
        #expect(throws: WavLoadError.unsupportedSampleRate(found: 44_100, expected: 48_000)) {
            _ = try WavFileLoader.load(data: badRateData, label: "44k.wav")
        }

        let monoData = WavFileLoader.encode16BitWAVData(interleavedChannels: [validL], sampleRate: 48_000)
        #expect(throws: WavLoadError.unsupportedChannelCount(found: 1, expected: 2)) {
            _ = try WavFileLoader.load(data: monoData, label: "mono.wav")
        }

        let junkData = Data("NOT_A_WAV_FILE_HEADER".utf8)
        #expect(throws: WavLoadError.notRiffWave(label: "junk.wav")) {
            _ = try WavFileLoader.load(data: junkData, label: "junk.wav")
        }

        let truncated = Data(validData.prefix(validData.count - 4))
        do {
            _ = try WavFileLoader.load(data: truncated, label: "trunc.wav")
            Issue.record("Expected corruptDataChunk error for truncated WAV")
        } catch let err as WavLoadError {
            if case .corruptDataChunk = err {
                // expected
            } else {
                Issue.record("Unexpected WavLoadError case: \(err)")
            }
        }
    }

    @Test("Clearing or failing a strip source silences only that path while the other continues undisturbed")
    func invalidStripSourceSilencesOnlyAffectedPath() {
        let engine = MixEngine()
        let goodGuide = StereoPCMBuffer(
            left: [Float](repeating: 0.4, count: 1024),
            right: [Float](repeating: 0.4, count: 1024),
            label: "GoodGuide"
        )
        let oldGuitar = StereoPCMBuffer(
            left: [Float](repeating: 0.3, count: 1024),
            right: [Float](repeating: 0.3, count: 1024),
            label: "OldGuitar"
        )
        engine.setSource(oldGuitar, for: .guitar)
        engine.setSource(goodGuide, for: .guide)
        engine.play(.guitar)
        engine.play(.guide)

        _ = engine.renderOffline(frameCount: 128)

        engine.clearSource(for: .guitar)
        let afterFail = engine.renderOffline(frameCount: 256)

        #expect(!engine.latestTelemetry().guitar.isPlaying)
        #expect(engine.latestTelemetry().guide.playheadFrame == 384)
        #expect(afterFail.left.allSatisfy { abs($0 - 0.4) <= 1e-6 })
        #expect(afterFail.right.allSatisfy { abs($0 - 0.4) <= 1e-6 })
    }

    @Test("Output starts disarmed, never auto-substitutes speakers, and disarms on missing, 44.1k, or unplugged device")
    @MainActor
    func outputStartsDisarmedAndNeverAutoSubstitutesSpeakers() {
        let builtInSpeakers = AudioOutputDeviceDescriptor(
            uid: "BuiltInSpeakerDevice",
            name: "MacBook Pro Speakers",
            outputChannelCount: 2,
            nominalSampleRate: 48_000.0
        )
        let blackHole44k = AudioOutputDeviceDescriptor(
            uid: "BlackHole2ch_UID",
            name: "BlackHole 2ch",
            outputChannelCount: 2,
            nominalSampleRate: 44_100.0
        )

        // Case A: Only speakers present -> starts disarmed with nil selection (never auto-selects speakers)
        let speakersOnlyBackend = MockAudioOutputBackend(devices: [builtInSpeakers])
        let sessionA = OutputSessionController(engine: MixEngine(), backend: speakersOnlyBackend)
        #expect(!sessionA.isArmed)
        #expect(sessionA.selectedDeviceUID == nil)
        #expect(!sessionA.armOutput())
        #expect(sessionA.isErrorStatus)
        #expect(!speakersOnlyBackend.isRunningHardwareOutput)
        #expect(speakersOnlyBackend.startHistory.isEmpty)

        // Case B: BlackHole 2ch at 44.1 kHz -> refuses to arm without mutating device settings or falling back to speakers
        let wrongRateBackend = MockAudioOutputBackend(devices: [builtInSpeakers, blackHole44k])
        let sessionB = OutputSessionController(engine: MixEngine(), backend: wrongRateBackend)
        #expect(!sessionB.isArmed)
        #expect(sessionB.selectedDeviceUID == "BlackHole2ch_UID")
        #expect(!sessionB.armOutput())
        #expect(!sessionB.isArmed)
        #expect(sessionB.isErrorStatus)
        #expect(sessionB.statusMessage.contains("48000 Hz"))
        #expect(!wrongRateBackend.isRunningHardwareOutput)
        #expect(wrongRateBackend.startHistory == ["BlackHole2ch_UID"])

        // Case C: Valid 48 kHz BlackHole 2ch arms explicitly, then unplugs -> disarms cleanly without speaker fallback
        let blackHole48k = AudioOutputDeviceDescriptor(
            uid: "BlackHole2ch_UID",
            name: "BlackHole 2ch",
            outputChannelCount: 2,
            nominalSampleRate: 48_000.0
        )
        let liveBackend = MockAudioOutputBackend(devices: [builtInSpeakers, blackHole48k])
        let sessionC = OutputSessionController(engine: MixEngine(), backend: liveBackend)
        #expect(!sessionC.isArmed)
        #expect(sessionC.armOutput())
        #expect(sessionC.isArmed)
        #expect(liveBackend.activeDeviceUID == "BlackHole2ch_UID")

        liveBackend.simulateUnplug()

        #expect(!sessionC.isArmed)
        #expect(sessionC.isErrorStatus)
        #expect(!liveBackend.isRunningHardwareOutput)
        #expect(liveBackend.activeDeviceUID == nil)
        #expect(liveBackend.startHistory == ["BlackHole2ch_UID"])
    }

    @Test("Local jfugue_walk_v1 fixtures half.wav and pad.wav decode at 48 kHz stereo and mix cleanly")
    func localWalkFixturesPadAndHalfLoadAndMixCleanly() throws {
        let dir = URL(fileURLWithPath: "/Users/farles/git/mrt3-goose/data/eval/elevated_poc/jfugue_walk_v1", isDirectory: true)
        let halfURL = dir.appendingPathComponent("half.wav")
        let padURL = dir.appendingPathComponent("pad.wav")

        guard FileManager.default.fileExists(atPath: halfURL.path),
              FileManager.default.fileExists(atPath: padURL.path) else {
            return
        }

        let halfBuf = try WavFileLoader.load(url: halfURL)
        let padBuf = try WavFileLoader.load(url: padURL)

        #expect(halfBuf.sampleRate == 48_000)
        #expect(padBuf.sampleRate == 48_000)
        #expect(halfBuf.frameCount == 1_536_000) // 32.0 s @ 48 kHz
        #expect(padBuf.frameCount == 1_536_000)

        let engine = MixEngine()
        engine.setSource(halfBuf, for: .guitar)
        engine.setSource(padBuf, for: .guide)
        engine.setStripTrimDB(-3.0, for: .guitar, immediate: true)
        engine.setStripTrimDB(-3.0, for: .guide, immediate: true)
        engine.play(.guitar)
        engine.play(.guide)

        let firstSecond = engine.renderOffline(frameCount: 48_000)
        #expect(firstSecond.snapshot.guitar.windowMeter.maxPeak > 0.01)
        #expect(firstSecond.snapshot.guide.windowMeter.maxPeak > 0.01)
        #expect(firstSecond.snapshot.masterWindowMeter.combinedRMS > 0.005)
    }
}
