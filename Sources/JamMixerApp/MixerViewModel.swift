import Foundation
import AppKit
import Combine
import UniformTypeIdentifiers
import JamMixerCore

public struct StripUIState {
    public var sourceLabel: String = "Empty (Silent)"
    public var sourceDetail: String = "Select a 48 kHz stereo WAV or simulated source"
    public var errorMessage: String?
    public var trimDB: Double = 0.0
    public var isMuted: Bool = false
    public var isLooping: Bool = true
    public var isDropTargeted: Bool = false
    public var telemetry: StripTelemetry = StripTelemetry()

    public var hasLoadedSource: Bool {
        telemetry.frameCount > 0
    }

    public var formattedPosition: String {
        guard telemetry.frameCount > 0 else { return "0:00.0 / 0:00.0" }
        let curSec = Double(telemetry.playheadFrame) / AudioConstants.sampleRateDouble
        let totSec = Double(telemetry.frameCount) / AudioConstants.sampleRateDouble
        return "\(Self.formatTime(curSec)) / \(Self.formatTime(totSec))"
    }

    public var progressFraction: Double {
        guard telemetry.frameCount > 0 else { return 0.0 }
        return min(max(Double(telemetry.playheadFrame) / Double(telemetry.frameCount), 0.0), 1.0)
    }

    private static func formatTime(_ seconds: Double) -> String {
        let mins = Int(seconds) / 60
        let rem = seconds - Double(mins * 60)
        return String(format: "%d:%04.1f", mins, rem)
    }
}

@MainActor
public final class MixerViewModel: ObservableObject {
    public static let defaultWalkFixtureDirectory = "/Users/farles/git/mrt3-goose/data/eval/elevated_poc/jfugue_walk_v1"

    public let engine: MixEngine
    public let outputSession: OutputSessionController

    @Published public var guitar = StripUIState()
    @Published public var guide = StripUIState()

    @Published public var masterTrimDB: Double = 0.0
    @Published public var isMasterMuted: Bool = false
    @Published public var snapshot = EngineTelemetrySnapshot()

    @Published public var giveMeSpaceOffsetDB: Double = AudioConstants.defaultGiveMeSpaceOffsetDB
    @Published public var giveMeSpaceAttackSeconds: Double = AudioConstants.defaultGiveMeSpaceAttackSeconds
    @Published public var giveMeSpaceReleaseSeconds: Double = AudioConstants.defaultGiveMeSpaceReleaseSeconds
    @Published public private(set) var isGiveMeSpaceButtonHeld: Bool = false
    @Published public private(set) var isGiveMeSpaceKeyHeld: Bool = false

    @Published public private(set) var availableDevices: [AudioOutputDeviceDescriptor] = []
    @Published public private(set) var selectedDeviceUID: String?
    @Published public private(set) var isOutputArmed: Bool = false
    @Published public private(set) var outputStatusMessage: String = ""
    @Published public private(set) var isOutputError: Bool = false

    public let discoveredFixtureWAVs: [URL]

    private var telemetryTimer: Timer?

    public init(
        engine: MixEngine = MixEngine(),
        backend: AudioOutputBackend = CoreAudioHALOutputBackend(),
        enableLiveTimers: Bool = true
    ) {
        self.engine = engine
        self.outputSession = OutputSessionController(
            engine: engine,
            backend: backend,
            enableOfflinePreviewWhenDisarmed: enableLiveTimers
        )
        self.discoveredFixtureWAVs = Self.discoverWalkFixtures()

        syncOutputSessionState()
        self.outputSession.onStateChange = { [weak self] in
            Task { @MainActor in
                self?.syncOutputSessionState()
            }
        }

        if enableLiveTimers {
            self.telemetryTimer = Timer.scheduledTimer(withTimeInterval: 1.0 / 30.0, repeats: true) { [weak self] _ in
                Task { @MainActor in
                    self?.refreshTelemetry()
                }
            }
        }
        refreshTelemetry()
    }

    deinit {
        telemetryTimer?.invalidate()
    }

    private static func discoverWalkFixtures() -> [URL] {
        let dirURL = URL(fileURLWithPath: defaultWalkFixtureDirectory, isDirectory: true)
        guard let items = try? FileManager.default.contentsOfDirectory(
            at: dirURL,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        ) else {
            return []
        }
        return items
            .filter { $0.pathExtension.lowercased() == "wav" }
            .sorted { $0.lastPathComponent.localizedCaseInsensitiveCompare($1.lastPathComponent) == .orderedAscending }
    }

    public func refreshTelemetry() {
        let latest = engine.latestTelemetry()
        snapshot = latest
        guitar.telemetry = latest.guitar
        guide.telemetry = latest.guide
    }

    private func syncOutputSessionState() {
        availableDevices = outputSession.devices
        selectedDeviceUID = outputSession.selectedDeviceUID
        isOutputArmed = outputSession.isArmed
        outputStatusMessage = outputSession.statusMessage
        isOutputError = outputSession.isErrorStatus
    }

    // MARK: - Source Loading (Decoded Strictly Outside Audio Callback)

    public func chooseWAVFile(for strip: StripID) {
        let panel = NSOpenPanel()
        panel.title = "Select 48 kHz Stereo PCM WAV for \(strip.title)"
        panel.allowedContentTypes = [UTType.wav]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        if FileManager.default.fileExists(atPath: Self.defaultWalkFixtureDirectory) {
            panel.directoryURL = URL(fileURLWithPath: Self.defaultWalkFixtureDirectory, isDirectory: true)
        }
        if panel.runModal() == .OK, let url = panel.url {
            loadWAV(url: url, for: strip, autoPlay: false)
        }
    }

    public func loadWAV(url: URL, for strip: StripID, autoPlay: Bool = false) {
        do {
            let buffer = try WavFileLoader.load(url: url)
            engine.setSource(buffer, for: strip, resetPlayhead: true)
            if autoPlay {
                engine.play(strip)
            }
            let detail = String(format: "48.0 kHz · 2 ch PCM · %.1f s", buffer.durationSeconds)
            updateStripMetadata(
                strip,
                label: url.lastPathComponent,
                detail: detail,
                error: nil
            )
        } catch {
            // Keep affected path silent on missing/invalid file; never substitute mic or fallback source.
            engine.clearSource(for: strip)
            let msg = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            updateStripMetadata(
                strip,
                label: "Invalid / Missing WAV (Silent)",
                detail: url.lastPathComponent,
                error: msg
            )
        }
        refreshTelemetry()
    }

    public func loadSimulatedSource(_ kind: SimulatedSourceKind, for strip: StripID, autoPlay: Bool = false) {
        let buffer = SimulatedAudioSource.makeBuffer(kind: kind)
        engine.setSource(buffer, for: strip, resetPlayhead: true)
        if autoPlay {
            engine.play(strip)
        }
        let detail = String(format: "48.0 kHz · 2 ch Simulated · %.1f s loop", buffer.durationSeconds)
        updateStripMetadata(strip, label: kind.displayName, detail: detail, error: nil)
        refreshTelemetry()
    }

    public func clearStripSource(_ strip: StripID) {
        engine.clearSource(for: strip)
        updateStripMetadata(
            strip,
            label: "Empty (Silent)",
            detail: "Select a 48 kHz stereo WAV or simulated source",
            error: nil
        )
        refreshTelemetry()
    }

    /// Loads `half.wav` on Guitar and `pad.wav` on Guide from the local jfugue_walk_v1 fixtures directory.
    public func loadWalkStandInPair(autoPlay: Bool = false) {
        let base = URL(fileURLWithPath: Self.defaultWalkFixtureDirectory, isDirectory: true)
        let halfURL = base.appendingPathComponent("half.wav")
        let padURL = base.appendingPathComponent("pad.wav")
        loadWAV(url: halfURL, for: .guitar, autoPlay: autoPlay)
        loadWAV(url: padURL, for: .guide, autoPlay: autoPlay)
    }

    public func loadSimulatedPair(autoPlay: Bool = false) {
        loadSimulatedSource(.guitarArpeggio, for: .guitar, autoPlay: autoPlay)
        loadSimulatedSource(.guideHarmonicPad, for: .guide, autoPlay: autoPlay)
    }

    private func updateStripMetadata(_ strip: StripID, label: String, detail: String, error: String?) {
        switch strip {
        case .guitar:
            guitar.sourceLabel = label
            guitar.sourceDetail = detail
            guitar.errorMessage = error
        case .guide:
            guide.sourceLabel = label
            guide.sourceDetail = detail
            guide.errorMessage = error
        }
    }

    // MARK: - Transport & Strip Controls

    public func togglePlay(_ strip: StripID) {
        let currentlyPlaying = (strip == .guitar) ? guitar.telemetry.isPlaying : guide.telemetry.isPlaying
        if currentlyPlaying {
            engine.stop(strip, resetToStart: false)
        } else {
            engine.play(strip)
        }
        refreshTelemetry()
    }

    public func play(_ strip: StripID) {
        engine.play(strip)
        refreshTelemetry()
    }

    public func stop(_ strip: StripID) {
        engine.stop(strip, resetToStart: true)
        refreshTelemetry()
    }

    public func restart(_ strip: StripID) {
        let wasPlaying = (strip == .guitar) ? guitar.telemetry.isPlaying : guide.telemetry.isPlaying
        engine.restart(strip, autoPlay: wasPlaying || true)
        refreshTelemetry()
    }

    public func playBoth() {
        engine.play(.guitar)
        engine.play(.guide)
        refreshTelemetry()
    }

    public func stopBoth() {
        engine.stop(.guitar, resetToStart: true)
        engine.stop(.guide, resetToStart: true)
        refreshTelemetry()
    }

    public func setLooping(_ isLooping: Bool, for strip: StripID) {
        switch strip {
        case .guitar: guitar.isLooping = isLooping
        case .guide: guide.isLooping = isLooping
        }
        engine.setLooping(isLooping, for: strip)
    }

    public func setDropTargeted(_ targeted: Bool, for strip: StripID) {
        switch strip {
        case .guitar:
            if guitar.isDropTargeted != targeted { guitar.isDropTargeted = targeted }
        case .guide:
            if guide.isDropTargeted != targeted { guide.isDropTargeted = targeted }
        }
    }

    public func setTrimDB(_ db: Double, for strip: StripID) {
        let clamped = min(max(db, AudioConstants.minTrimDB), AudioConstants.maxTrimDB)
        switch strip {
        case .guitar: guitar.trimDB = clamped
        case .guide: guide.trimDB = clamped
        }
        engine.setStripTrimDB(clamped, for: strip)
    }

    public func toggleMute(_ strip: StripID) {
        switch strip {
        case .guitar:
            guitar.isMuted.toggle()
            engine.setStripMuted(guitar.isMuted, for: .guitar)
        case .guide:
            guide.isMuted.toggle()
            engine.setStripMuted(guide.isMuted, for: .guide)
        }
    }

    public func setMasterTrim(_ db: Double) {
        let clamped = min(max(db, AudioConstants.minTrimDB), AudioConstants.maxTrimDB)
        masterTrimDB = clamped
        engine.setMasterTrimDB(clamped)
    }

    public func toggleMasterMute() {
        isMasterMuted.toggle()
        engine.setMasterMuted(isMasterMuted)
    }

    public func clearOverloadLatch() {
        engine.clearOverloadLatch()
        refreshTelemetry()
    }

    public func applyBalancePreset(guitarDB: Double, guideDB: Double, masterDB: Double) {
        setTrimDB(guitarDB, for: .guitar)
        setTrimDB(guideDB, for: .guide)
        setMasterTrim(masterDB)
    }

    // MARK: - Give Me Space Gesture & Focus Loss Safety

    public var isGiveMeSpaceActive: Bool {
        isGiveMeSpaceButtonHeld || isGiveMeSpaceKeyHeld
    }

    public func setGiveMeSpaceButtonHeld(_ held: Bool) {
        guard isGiveMeSpaceButtonHeld != held else { return }
        isGiveMeSpaceButtonHeld = held
        engine.setGiveMeSpaceHeld(isGiveMeSpaceActive)
    }

    public func setGiveMeSpaceKeyHeld(_ held: Bool) {
        guard isGiveMeSpaceKeyHeld != held else { return }
        isGiveMeSpaceKeyHeld = held
        engine.setGiveMeSpaceHeld(isGiveMeSpaceActive)
    }

    public func handleFocusLost() {
        if isGiveMeSpaceButtonHeld || isGiveMeSpaceKeyHeld {
            isGiveMeSpaceButtonHeld = false
            isGiveMeSpaceKeyHeld = false
        }
        engine.handleFocusLost()
    }

    public func updateGiveMeSpaceOffsetDB(_ db: Double) {
        let clamped = min(max(db, -36.0), 0.0)
        giveMeSpaceOffsetDB = clamped
        engine.configureGiveMeSpace(offsetDB: clamped)
    }

    public func updateGiveMeSpaceAttackSeconds(_ seconds: Double) {
        let clamped = min(max(seconds, 0.05), 5.0)
        giveMeSpaceAttackSeconds = clamped
        engine.configureGiveMeSpace(attackSeconds: clamped)
    }

    public func updateGiveMeSpaceReleaseSeconds(_ seconds: Double) {
        let clamped = min(max(seconds, 0.05), 5.0)
        giveMeSpaceReleaseSeconds = clamped
        engine.configureGiveMeSpace(releaseSeconds: clamped)
    }

    // MARK: - Output Routing Controls

    public func refreshOutputDevices() {
        outputSession.refreshDevices()
        syncOutputSessionState()
    }

    public func selectOutputDevice(uid: String?) {
        outputSession.selectDevice(uid: uid)
        syncOutputSessionState()
    }

    public func toggleOutputArmed() {
        if outputSession.isArmed {
            outputSession.disarm()
        } else {
            _ = outputSession.armOutput(resumeOfflineClockOnFailure: true)
        }
        syncOutputSessionState()
    }
}
