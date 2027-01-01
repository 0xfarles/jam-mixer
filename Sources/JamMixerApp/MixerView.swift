import SwiftUI
import UniformTypeIdentifiers
import JamMixerCore

public struct MixerView: View {
    @ObservedObject var viewModel: MixerViewModel
    @Environment(\.scenePhase) private var scenePhase

    public init(viewModel: MixerViewModel) {
        self.viewModel = viewModel
    }

    public var body: some View {
        VStack(spacing: 12) {
            headerRoutingBar
            statusBanner
            HStack(alignment: .top, spacing: 12) {
                StripColumnView(
                    strip: .guitar,
                    state: viewModel.guitar,
                    accentColor: Color(red: 0.22, green: 0.67, blue: 0.98),
                    giveMeSpaceOffsetDB: nil,
                    viewModel: viewModel
                )
                StripColumnView(
                    strip: .guide,
                    state: viewModel.guide,
                    accentColor: Color(red: 0.62, green: 0.48, blue: 0.98),
                    giveMeSpaceOffsetDB: viewModel.snapshot.giveMeSpaceCurrentOffsetDB,
                    viewModel: viewModel
                )
                MasterColumnView(viewModel: viewModel)
            }
            giveMeSpaceBar
        }
        .padding(14)
        .frame(minWidth: 940, idealWidth: 1020, minHeight: 670, idealHeight: 700)
        .background(Color(red: 0.08, green: 0.09, blue: 0.11))
        .preferredColorScheme(.dark)
        .onChange(of: scenePhase) { _, newPhase in
            if newPhase != .active {
                viewModel.handleFocusLost()
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.willResignActiveNotification)) { _ in
            viewModel.handleFocusLost()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didResignKeyNotification)) { _ in
            viewModel.handleFocusLost()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didResignMainNotification)) { _ in
            viewModel.handleFocusLost()
        }
    }

    // MARK: - Top Routing & Quick-Fixture Bar

    private var headerRoutingBar: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 8) {
                    Text("JAM MIXER")
                        .font(.system(size: 15, weight: .black, design: .rounded))
                        .foregroundStyle(.white)
                    Text("48 kHz STEREO · A2A SEND")
                        .font(.system(size: 10, weight: .bold, design: .monospaced))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Color.white.opacity(0.10))
                        .clipShape(Capsule())
                        .foregroundStyle(Color(white: 0.80))
                }
                Text("Guitar + Guide → Master → BlackHole 2ch → Hello A2A  •  App Monitor: OFF")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(Color(white: 0.62))
                    .lineLimit(1)
            }
            .layoutPriority(0)

            Spacer(minLength: 8)

            HStack(spacing: 6) {
                if !viewModel.discoveredFixtureWAVs.isEmpty {
                    Button {
                        viewModel.loadWalkStandInPair(autoPlay: false)
                    } label: {
                        Label("Walk WAVs", systemImage: "waveform.badge.plus")
                            .font(.system(size: 11, weight: .semibold))
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .help("Loads half.wav on Guitar and pad.wav on Guide")
                }

                Button {
                    viewModel.loadSimulatedPair(autoPlay: false)
                } label: {
                    Label("Sim Pair", systemImage: "sparkles")
                        .font(.system(size: 11, weight: .semibold))
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .help("Loads built-in 48 kHz simulated Guitar riff and Guide chord pad")

                Button {
                    viewModel.playBoth()
                } label: {
                    Label("Play All", systemImage: "play.fill")
                        .font(.system(size: 11, weight: .semibold))
                }
                .buttonStyle(.bordered)
                .controlSize(.small)

                Button {
                    viewModel.stopBoth()
                } label: {
                    Label("Stop All", systemImage: "stop.fill")
                        .font(.system(size: 11, weight: .semibold))
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
            .fixedSize()

            Divider()
                .frame(height: 24)

            // Explicit Output Device Picker + Arm Toggle
            HStack(spacing: 6) {
                Picker("Output", selection: Binding(
                    get: { viewModel.selectedDeviceUID ?? "__offline__" },
                    set: { newVal in
                        viewModel.selectOutputDevice(uid: newVal == "__offline__" ? nil : newVal)
                    }
                )) {
                    Text("Offline Preview (No Hardware Out)").tag("__offline__")
                    ForEach(viewModel.availableDevices) { dev in
                        Text(dev.summaryLabel).tag(dev.uid)
                    }
                }
                .labelsHidden()
                .controlSize(.small)
                .frame(width: 215)

                Button {
                    viewModel.refreshOutputDevices()
                } label: {
                    Image(systemName: "arrow.clockwise")
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .help("Refresh Core Audio output devices (read-only)")

                Button {
                    viewModel.toggleOutputArmed()
                } label: {
                    HStack(spacing: 5) {
                        Circle()
                            .fill(viewModel.isOutputArmed ? Color.green : Color.gray)
                            .frame(width: 8, height: 8)
                        Text(viewModel.isOutputArmed ? "ARMED" : "DISARMED")
                            .font(.system(size: 11, weight: .bold, design: .monospaced))
                            .foregroundStyle(.white)
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(
                        RoundedRectangle(cornerRadius: 6)
                            .fill(viewModel.isOutputArmed
                                  ? Color.green.opacity(0.22)
                                  : Color.white.opacity(0.08))
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 6)
                            .stroke(viewModel.isOutputArmed ? Color.green : Color.white.opacity(0.22), lineWidth: 1)
                    )
                }
                .buttonStyle(.plain)
                .fixedSize()
            }
            .fixedSize()
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(
            RoundedRectangle(cornerRadius: 10)
                .fill(Color(red: 0.12, green: 0.13, blue: 0.16))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10)
                .stroke(Color.white.opacity(0.08), lineWidth: 1)
        )
    }

    private var statusBanner: some View {
        let nonBlackHoleArmedOrSelected: Bool = {
            guard let uid = viewModel.selectedDeviceUID,
                  let dev = viewModel.availableDevices.first(where: { $0.uid == uid }) else {
                return false
            }
            return !dev.isBlackHole2ch
        }()

        let tint: Color = viewModel.isOutputError
            ? Color.red
            : (nonBlackHoleArmedOrSelected ? Color.orange : (viewModel.isOutputArmed ? Color.green : Color.blue))

        return HStack(spacing: 8) {
            Image(systemName: viewModel.isOutputError
                  ? "exclamationmark.triangle.fill"
                  : (viewModel.isOutputArmed ? "checkmark.circle.fill" : "shield.lefthalf.filled"))
                .foregroundStyle(tint)
                .font(.system(size: 12, weight: .bold))

            Text(viewModel.outputStatusMessage)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(Color(white: 0.88))
                .lineLimit(1)

            Spacer()

            Menu("Balance Presets") {
                Button("Unity Reference (Guitar 0 dB · Guide 0 dB · Master 0 dB)") {
                    viewModel.applyBalancePreset(guitarDB: 0.0, guideDB: 0.0, masterDB: 0.0)
                }
                Button("Headroom Safe (Guitar -3 dB · Guide -3 dB · Master 0 dB)") {
                    viewModel.applyBalancePreset(guitarDB: -3.0, guideDB: -3.0, masterDB: 0.0)
                }
                Button("Hypothesis +6 dB Guitar Over Guide (Guitar -3 dB · Guide -9 dB)") {
                    viewModel.applyBalancePreset(guitarDB: -3.0, guideDB: -9.0, masterDB: 0.0)
                }
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .font(.system(size: 11, weight: .semibold))
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(
            RoundedRectangle(cornerRadius: 8)
                .fill(tint.opacity(0.12))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 8)
                .stroke(tint.opacity(0.35), lineWidth: 1)
        )
    }

    // MARK: - Give Me Space Gesture & Parameter Strip

    private var giveMeSpaceBar: some View {
        let currentOffset = viewModel.snapshot.giveMeSpaceCurrentOffsetDB
        let targetOffset = viewModel.giveMeSpaceOffsetDB
        let duckFraction: Double = targetOffset < -0.01
            ? min(max(currentOffset / targetOffset, 0.0), 1.0)
            : 0.0
        let isHeld = viewModel.isGiveMeSpaceActive || viewModel.snapshot.isGiveMeSpaceHeld

        return HStack(spacing: 14) {
            // Press-and-hold tactile button
            ZStack {
                RoundedRectangle(cornerRadius: 10)
                    .fill(
                        isHeld
                        ? LinearGradient(
                            colors: [Color(red: 0.56, green: 0.30, blue: 0.96), Color(red: 0.36, green: 0.18, blue: 0.76)],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                        : LinearGradient(
                            colors: [Color(red: 0.20, green: 0.19, blue: 0.28), Color(red: 0.15, green: 0.15, blue: 0.21)],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 10)
                            .stroke(
                                isHeld ? Color(red: 0.78, green: 0.62, blue: 1.0) : Color.white.opacity(0.18),
                                lineWidth: isHeld ? 2 : 1
                            )
                    )

                HStack(spacing: 10) {
                    Image(systemName: isHeld ? "waveform.path.ecg.rectangle.fill" : "hand.tap.fill")
                        .font(.system(size: 18, weight: .bold))
                        .foregroundStyle(.white)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(isHeld ? "GIVING SPACE (HOLDING)" : "HOLD · GIVE ME SPACE")
                            .font(.system(size: 13, weight: .black, design: .rounded))
                            .foregroundStyle(.white)
                        Text("Hold click or Spacebar · Release to recover Guide smoothly")
                            .font(.system(size: 10, weight: .medium))
                            .foregroundStyle(Color.white.opacity(0.75))
                    }
                }
                .padding(.horizontal, 14)
            }
            .frame(width: 320, height: 56)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { _ in
                        if !viewModel.isGiveMeSpaceButtonHeld {
                            viewModel.setGiveMeSpaceButtonHeld(true)
                        }
                    }
                    .onEnded { _ in
                        viewModel.setGiveMeSpaceButtonHeld(false)
                    }
            )

            // Live Offset Telemetry Meter
            VStack(alignment: .leading, spacing: 5) {
                HStack {
                    Text("Guide Duck Offset")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(Color(white: 0.65))
                    Spacer()
                    Text(DSPMath.formatTrimDB(currentOffset))
                        .font(.system(size: 12, weight: .bold, design: .monospaced))
                        .foregroundStyle(abs(currentOffset) > 0.05 ? Color(red: 0.78, green: 0.62, blue: 1.0) : Color(white: 0.82))
                }

                GeometryReader { geo in
                    ZStack(alignment: .leading) {
                        RoundedRectangle(cornerRadius: 4)
                            .fill(Color.black.opacity(0.45))
                        RoundedRectangle(cornerRadius: 4)
                            .fill(Color(red: 0.64, green: 0.46, blue: 0.98))
                            .frame(width: max(0, geo.size.width * duckFraction))
                    }
                }
                .frame(height: 10)

                Text(viewModel.guide.isMuted
                     ? "Guide is MUTED (stays silent during gesture)"
                     : "Saved Guide fader (\(DSPMath.formatTrimDB(viewModel.guide.trimDB))) stays intact")
                    .font(.system(size: 10))
                    .foregroundStyle(Color(white: 0.55))
            }
            .frame(minWidth: 190)

            Divider()
                .frame(height: 44)

            // Editable Starting Parameters (-12 dB, 500 ms attack, 1.0 s release)
            HStack(spacing: 14) {
                VStack(alignment: .leading, spacing: 3) {
                    HStack {
                        Text("Offset")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(Color(white: 0.65))
                        Spacer()
                        Text(String(format: "%.1f dB", viewModel.giveMeSpaceOffsetDB))
                            .font(.system(size: 11, weight: .bold, design: .monospaced))
                    }
                    Slider(
                        value: Binding(
                            get: { viewModel.giveMeSpaceOffsetDB },
                            set: { viewModel.updateGiveMeSpaceOffsetDB(($0 * 2.0).rounded() / 2.0) }
                        ),
                        in: -24.0...0.0
                    )
                    .tint(Color(red: 0.64, green: 0.46, blue: 0.98))
                }
                .frame(width: 115)

                VStack(alignment: .leading, spacing: 3) {
                    HStack {
                        Text("Ease Down")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(Color(white: 0.65))
                        Spacer()
                        Text(String(format: "%.0f ms", viewModel.giveMeSpaceAttackSeconds * 1000.0))
                            .font(.system(size: 11, weight: .bold, design: .monospaced))
                    }
                    Slider(
                        value: Binding(
                            get: { viewModel.giveMeSpaceAttackSeconds },
                            set: { viewModel.updateGiveMeSpaceAttackSeconds(($0 * 20.0).rounded() / 20.0) }
                        ),
                        in: 0.05...2.50
                    )
                    .tint(Color(red: 0.64, green: 0.46, blue: 0.98))
                }
                .frame(width: 115)

                VStack(alignment: .leading, spacing: 3) {
                    HStack {
                        Text("Release")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(Color(white: 0.65))
                        Spacer()
                        Text(String(format: "%.2f s", viewModel.giveMeSpaceReleaseSeconds))
                            .font(.system(size: 11, weight: .bold, design: .monospaced))
                    }
                    Slider(
                        value: Binding(
                            get: { viewModel.giveMeSpaceReleaseSeconds },
                            set: { viewModel.updateGiveMeSpaceReleaseSeconds(($0 * 20.0).rounded() / 20.0) }
                        ),
                        in: 0.10...4.00
                    )
                    .tint(Color(red: 0.64, green: 0.46, blue: 0.98))
                }
                .frame(width: 115)
            }
        }
        .padding(12)
        .background(
            RoundedRectangle(cornerRadius: 10)
                .fill(Color(red: 0.12, green: 0.13, blue: 0.16))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10)
                .stroke(Color.white.opacity(0.08), lineWidth: 1)
        )
    }
}

// MARK: - Strip Column (Guitar or Guide)

private struct StripColumnView: View {
    let strip: StripID
    let state: StripUIState
    let accentColor: Color
    let giveMeSpaceOffsetDB: Double?
    @ObservedObject var viewModel: MixerViewModel

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            // Strip Title & State Badge
            HStack {
                VStack(alignment: .leading, spacing: 1) {
                    Text(strip.title.uppercased())
                        .font(.system(size: 14, weight: .black, design: .rounded))
                        .foregroundStyle(accentColor)
                    Text(strip.subtitle)
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(Color(white: 0.58))
                }
                Spacer()
                statusPill
            }

            // Source Card + Pickers
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    Image(systemName: state.errorMessage != nil
                          ? "exclamationmark.octagon.fill"
                          : (state.hasLoadedSource ? "waveform" : "waveform.slash"))
                        .foregroundStyle(state.errorMessage != nil ? .red : accentColor)
                        .font(.system(size: 12, weight: .bold))
                    Text(state.sourceLabel)
                        .font(.system(size: 12, weight: .bold))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }

                Text(state.sourceDetail)
                    .font(.system(size: 10, weight: .medium, design: .monospaced))
                    .foregroundStyle(Color(white: 0.62))
                    .lineLimit(1)

                if let err = state.errorMessage {
                    Text(err)
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(Color(red: 1.0, green: 0.48, blue: 0.48))
                        .fixedSize(horizontal: false, vertical: true)
                }

                // Playhead progress & timestamp
                VStack(spacing: 3) {
                    GeometryReader { geo in
                        ZStack(alignment: .leading) {
                            RoundedRectangle(cornerRadius: 2.5)
                                .fill(Color.white.opacity(0.08))
                            RoundedRectangle(cornerRadius: 2.5)
                                .fill(accentColor)
                                .frame(width: geo.size.width * state.progressFraction)
                        }
                    }
                    .frame(height: 5)

                    HStack {
                        Text(state.formattedPosition)
                            .font(.system(size: 10, weight: .medium, design: .monospaced))
                            .foregroundStyle(Color(white: 0.60))
                        Spacer()
                        Text("Drop 48k WAV")
                            .font(.system(size: 9, weight: .medium))
                            .foregroundStyle(Color(white: 0.42))
                    }
                }

                HStack(spacing: 6) {
                    Button {
                        viewModel.chooseWAVFile(for: strip)
                    } label: {
                        Label("WAV…", systemImage: "folder")
                            .font(.system(size: 11, weight: .semibold))
                    }
                    .buttonStyle(.bordered)

                    Menu("Sources ▾") {
                        if !viewModel.discoveredFixtureWAVs.isEmpty {
                            Section("Local 48 kHz Fixtures (jfugue_walk_v1)") {
                                ForEach(viewModel.discoveredFixtureWAVs, id: \.path) { url in
                                    Button(url.lastPathComponent) {
                                        viewModel.loadWAV(url: url, for: strip, autoPlay: false)
                                    }
                                }
                            }
                        }
                        Section("Simulated 48 kHz Stereo Inputs") {
                            ForEach(SimulatedSourceKind.allCases) { sim in
                                Button(sim.displayName) {
                                    viewModel.loadSimulatedSource(sim, for: strip, autoPlay: false)
                                }
                            }
                        }
                        Divider()
                        Button("Clear Source (Silent)") {
                            viewModel.clearStripSource(strip)
                        }
                    }
                    .font(.system(size: 11, weight: .semibold))
                }
            }
            .padding(9)
            .background(
                RoundedRectangle(cornerRadius: 8)
                    .fill(Color.black.opacity(0.28))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 8)
                    .stroke(state.isDropTargeted ? accentColor : Color.white.opacity(0.08), lineWidth: state.isDropTargeted ? 2 : 1)
            )

            // Transport Row (Play / Stop / Restart / Loop)
            HStack(spacing: 6) {
                Button {
                    viewModel.play(strip)
                } label: {
                    Label("Play", systemImage: "play.fill")
                        .font(.system(size: 11, weight: .bold))
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .tint(state.telemetry.isPlaying ? accentColor : Color(white: 0.26))
                .disabled(!state.hasLoadedSource)

                Button {
                    viewModel.stop(strip)
                } label: {
                    Label("Stop", systemImage: "stop.fill")
                        .font(.system(size: 11, weight: .semibold))
                }
                .buttonStyle(.bordered)
                .disabled(!state.hasLoadedSource)

                Button {
                    viewModel.restart(strip)
                } label: {
                    Image(systemName: "backward.end.fill")
                        .font(.system(size: 11, weight: .semibold))
                }
                .buttonStyle(.bordered)
                .help("Restart strip from sample 0 without disturbing the other strip")
                .disabled(!state.hasLoadedSource)

                Toggle(isOn: Binding(
                    get: { state.isLooping },
                    set: { viewModel.setLooping($0, for: strip) }
                )) {
                    Image(systemName: "repeat")
                        .font(.system(size: 11, weight: .bold))
                }
                .toggleStyle(.button)
                .help("Loop 48 kHz source continuously")
            }

            // Fader + Dual L/R RMS & Peak Meters
            HStack(alignment: .bottom, spacing: 12) {
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text("TRIM")
                            .font(.system(size: 10, weight: .bold))
                            .foregroundStyle(Color(white: 0.62))
                        Spacer()
                        Button {
                            viewModel.setTrimDB(0.0, for: strip)
                        } label: {
                            Text(DSPMath.formatTrimDB(state.trimDB))
                                .font(.system(size: 13, weight: .bold, design: .monospaced))
                                .foregroundStyle(.white)
                        }
                        .buttonStyle(.plain)
                        .help("Click to reset trim to 0.0 dB")
                    }

                    Slider(
                        value: Binding(
                            get: { state.trimDB },
                            set: { viewModel.setTrimDB($0, for: strip) }
                        ),
                        in: AudioConstants.minTrimDB...AudioConstants.maxTrimDB
                    )
                    .tint(accentColor)

                    HStack(spacing: 4) {
                        ForEach([-12.0, -6.0, 0.0, 6.0], id: \.self) { preset in
                            Button(preset == 0 ? "0" : String(format: "%+.0f", preset)) {
                                viewModel.setTrimDB(preset, for: strip)
                            }
                            .font(.system(size: 9, weight: .bold, design: .monospaced))
                            .buttonStyle(.bordered)
                            .controlSize(.mini)
                        }
                    }

                    if let offset = giveMeSpaceOffsetDB {
                        let effectiveDB = state.trimDB + offset
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Effective Send: \(state.isMuted ? "MUTED" : DSPMath.formatTrimDB(effectiveDB))")
                                .font(.system(size: 10, weight: .semibold, design: .monospaced))
                                .foregroundStyle(abs(offset) > 0.05 ? Color(red: 0.78, green: 0.62, blue: 1.0) : Color(white: 0.62))
                        }
                    }

                    Spacer(minLength: 4)

                    // Numeric RMS & Peak Readouts
                    VStack(alignment: .leading, spacing: 3) {
                        HStack {
                            Text("RMS")
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundStyle(Color(white: 0.58))
                            Spacer()
                            Text(DSPMath.formatDB(state.telemetry.ballisticMeter.combinedRMSDB))
                                .font(.system(size: 11, weight: .bold, design: .monospaced))
                                .foregroundStyle(Color(white: 0.88))
                        }
                        HStack {
                            Text("PEAK")
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundStyle(Color(white: 0.58))
                            Spacer()
                            Text(DSPMath.formatDB(state.telemetry.ballisticMeter.maxPeakDB))
                                .font(.system(size: 11, weight: .bold, design: .monospaced))
                                .foregroundStyle(state.telemetry.ballisticMeter.maxPeakDB >= 0.0 ? .red : Color(white: 0.88))
                        }
                    }
                    .padding(7)
                    .background(RoundedRectangle(cornerRadius: 6).fill(Color.black.opacity(0.26)))

                    Button {
                        viewModel.toggleMute(strip)
                    } label: {
                        HStack {
                            Image(systemName: state.isMuted ? "speaker.slash.fill" : "speaker.wave.2.fill")
                            Text(state.isMuted ? "MUTED" : "MUTE")
                                .font(.system(size: 12, weight: .black, design: .rounded))
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 7)
                        .background(
                            RoundedRectangle(cornerRadius: 7)
                                .fill(state.isMuted ? Color.red.opacity(0.85) : Color.white.opacity(0.09))
                        )
                        .foregroundStyle(.white)
                    }
                    .buttonStyle(.plain)
                }

                StereoVerticalMeterView(
                    reading: state.telemetry.ballisticMeter,
                    overloadLeft: false,
                    overloadRight: false,
                    height: 175
                )
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(
            RoundedRectangle(cornerRadius: 10)
                .fill(Color(red: 0.12, green: 0.13, blue: 0.16))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10)
                .stroke(Color.white.opacity(0.08), lineWidth: 1)
        )
        .onDrop(
            of: [UTType.fileURL],
            isTargeted: Binding(
                get: { state.isDropTargeted },
                set: { viewModel.setDropTargeted($0, for: strip) }
            )
        ) { providers in
            guard let provider = providers.first else { return false }
            _ = provider.loadObject(ofClass: URL.self) { url, _ in
                guard let url else { return }
                Task { @MainActor in
                    viewModel.loadWAV(url: url, for: strip, autoPlay: false)
                }
            }
            return true
        }
    }

    private var statusPill: some View {
        let (label, color): (String, Color) = {
            if state.errorMessage != nil { return ("INVALID FILE", .red) }
            if state.isMuted { return ("MUTED", .red) }
            if state.telemetry.isPlaying { return ("PLAYING", .green) }
            if state.hasLoadedSource { return ("READY", .gray) }
            return ("SILENT", .gray.opacity(0.7))
        }()

        return Text(label)
            .font(.system(size: 9, weight: .black, design: .monospaced))
            .padding(.horizontal, 7)
            .padding(.vertical, 3)
            .background(color.opacity(0.20))
            .foregroundStyle(color)
            .clipShape(Capsule())
    }
}

// MARK: - Master Sum Column (Pre-Protection Stereo Peaks, Latched Overload, Large Mute)

private struct MasterColumnView: View {
    @ObservedObject var viewModel: MixerViewModel

    var body: some View {
        let snap = viewModel.snapshot
        let meter = snap.masterBallisticMeter

        VStack(alignment: .leading, spacing: 10) {
            HStack {
                VStack(alignment: .leading, spacing: 1) {
                    Text("MASTER SUM")
                        .font(.system(size: 14, weight: .black, design: .rounded))
                        .foregroundStyle(Color(red: 0.98, green: 0.76, blue: 0.24))
                    Text("Pre-Protection Stereo Bus → A2A")
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(Color(white: 0.58))
                }
                Spacer()
                Text(viewModel.isOutputArmed ? "LIVE OUT" : "PREVIEW")
                    .font(.system(size: 9, weight: .black, design: .monospaced))
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3)
                    .background((viewModel.isOutputArmed ? Color.green : Color.blue).opacity(0.20))
                    .foregroundStyle(viewModel.isOutputArmed ? Color.green : Color.cyan)
                    .clipShape(Capsule())
            }

            // Latched Overload Indicator (click to clear)
            Button {
                viewModel.clearOverloadLatch()
            } label: {
                HStack(spacing: 8) {
                    Circle()
                        .fill(snap.isOverloadLatched ? Color.red : Color.green.opacity(0.45))
                        .frame(width: 10, height: 10)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(snap.isOverloadLatched
                             ? "OVERLOAD LATCHED (\(overloadChannelsText(snap)))"
                             : "HEADROOM OK · NO OVERLOAD")
                            .font(.system(size: 10, weight: .black, design: .monospaced))
                            .foregroundStyle(.white)
                        Text(snap.isOverloadLatched
                             ? "Max pre-clamp peak \(DSPMath.formatDB(snap.maxLatchedPeakDB)) · Click to reset"
                             : String(format: "Margin: %.1f dB below 0 dBFS", min(snap.headroomMarginDB, 60.0)))
                            .font(.system(size: 9, weight: .medium))
                            .foregroundStyle(Color.white.opacity(0.75))
                    }
                    Spacer()
                }
                .padding(8)
                .background(
                    RoundedRectangle(cornerRadius: 8)
                        .fill(snap.isOverloadLatched ? Color.red.opacity(0.75) : Color.black.opacity(0.28))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 8)
                        .stroke(snap.isOverloadLatched ? Color.red : Color.white.opacity(0.10), lineWidth: 1)
                )
            }
            .buttonStyle(.plain)

            HStack(alignment: .bottom, spacing: 12) {
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text("MASTER TRIM")
                            .font(.system(size: 10, weight: .bold))
                            .foregroundStyle(Color(white: 0.62))
                        Spacer()
                        Button {
                            viewModel.setMasterTrim(0.0)
                        } label: {
                            Text(DSPMath.formatTrimDB(viewModel.masterTrimDB))
                                .font(.system(size: 13, weight: .bold, design: .monospaced))
                                .foregroundStyle(.white)
                        }
                        .buttonStyle(.plain)
                        .help("Click to reset Master trim to 0.0 dB")
                    }

                    Slider(
                        value: Binding(
                            get: { viewModel.masterTrimDB },
                            set: { viewModel.setMasterTrim($0) }
                        ),
                        in: AudioConstants.minTrimDB...AudioConstants.maxTrimDB
                    )
                    .tint(Color(red: 0.98, green: 0.76, blue: 0.24))

                    HStack(spacing: 4) {
                        ForEach([-12.0, -6.0, -3.0, 0.0], id: \.self) { preset in
                            Button(preset == 0 ? "0" : String(format: "%+.0f", preset)) {
                                viewModel.setMasterTrim(preset)
                            }
                            .font(.system(size: 9, weight: .bold, design: .monospaced))
                            .buttonStyle(.bordered)
                            .controlSize(.mini)
                        }
                    }

                    // Stereo L / R Peak & Sum RMS Table
                    VStack(alignment: .leading, spacing: 4) {
                        meterRow(label: "L PEAK", db: meter.peakLeftDB)
                        meterRow(label: "R PEAK", db: meter.peakRightDB)
                        meterRow(label: "SUM RMS", db: meter.combinedRMSDB)
                    }
                    .padding(8)
                    .background(RoundedRectangle(cornerRadius: 6).fill(Color.black.opacity(0.26)))

                    Spacer(minLength: 4)

                    // LARGE MASTER MUTE
                    Button {
                        viewModel.toggleMasterMute()
                    } label: {
                        VStack(spacing: 3) {
                            HStack(spacing: 6) {
                                Image(systemName: viewModel.isMasterMuted ? "speaker.slash.circle.fill" : "speaker.slash.fill")
                                    .font(.system(size: 16, weight: .black))
                                Text(viewModel.isMasterMuted ? "MASTER MUTED" : "MASTER MUTE")
                                    .font(.system(size: 14, weight: .black, design: .rounded))
                            }
                            Text(viewModel.isMasterMuted ? "A2A Send Silenced · Click to Unmute" : "Cut Entire Stereo Sum to A2A")
                                .font(.system(size: 9, weight: .semibold))
                                .foregroundStyle(Color.white.opacity(0.78))
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 14)
                        .background(
                            RoundedRectangle(cornerRadius: 9)
                                .fill(viewModel.isMasterMuted
                                      ? Color.red
                                      : Color(red: 0.34, green: 0.12, blue: 0.14))
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 9)
                                .stroke(viewModel.isMasterMuted ? Color.white : Color.red.opacity(0.55), lineWidth: 1.5)
                        )
                        .foregroundStyle(.white)
                    }
                    .buttonStyle(.plain)
                }

                StereoVerticalMeterView(
                    reading: meter,
                    overloadLeft: snap.overloadLeftLatched,
                    overloadRight: snap.overloadRightLatched,
                    height: 235
                )
            }
        }
        .padding(12)
        .frame(width: 285)
        .frame(maxHeight: .infinity, alignment: .topLeading)
        .background(
            RoundedRectangle(cornerRadius: 10)
                .fill(Color(red: 0.13, green: 0.13, blue: 0.16))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10)
                .stroke(Color.white.opacity(0.10), lineWidth: 1)
        )
    }

    private func meterRow(label: String, db: Double) -> some View {
        HStack {
            Text(label)
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(Color(white: 0.58))
            Spacer()
            Text(DSPMath.formatDB(db))
                .font(.system(size: 11, weight: .bold, design: .monospaced))
                .foregroundStyle(db >= 0.0 ? .red : (db >= -3.0 ? .orange : Color(white: 0.90)))
        }
    }

    private func overloadChannelsText(_ snap: EngineTelemetrySnapshot) -> String {
        switch (snap.overloadLeftLatched, snap.overloadRightLatched) {
        case (true, true): return "L+R"
        case (true, false): return "L"
        case (false, true): return "R"
        case (false, false): return "-"
        }
    }
}

// MARK: - Stereo L/R RMS + Peak Vertical Meter with -6 dBFS Headroom & 0 dBFS Ticks

private struct StereoVerticalMeterView: View {
    let reading: StereoMeterReading
    let overloadLeft: Bool
    let overloadRight: Bool
    let height: CGFloat

    private let minDB: Double = -60.0
    private let maxDB: Double = 6.0

    private func normalized(_ db: Double) -> CGFloat {
        guard db.isFinite else { return 0.0 }
        let clamped = min(max(db, minDB), maxDB)
        return CGFloat((clamped - minDB) / (maxDB - minDB))
    }

    var body: some View {
        HStack(alignment: .bottom, spacing: 5) {
            // dB Scale Ticks
            VStack(alignment: .trailing, spacing: 0) {
                Text("+6").frame(maxHeight: .infinity, alignment: .top)
                Text(" 0").foregroundStyle(Color.red.opacity(0.85))
                Spacer()
                Text("-6").foregroundStyle(Color.yellow.opacity(0.85))
                Spacer()
                Text("-18")
                Spacer()
                Text("-36")
                Spacer()
                Text("-60")
            }
            .font(.system(size: 8, weight: .bold, design: .monospaced))
            .foregroundStyle(Color(white: 0.46))
            .frame(height: height)

            channelColumn(
                label: "L",
                rmsDB: reading.rmsLeftDB,
                peakDB: reading.peakLeftDB,
                overloaded: overloadLeft || reading.peakLeftDB >= 0.0
            )
            channelColumn(
                label: "R",
                rmsDB: reading.rmsRightDB,
                peakDB: reading.peakRightDB,
                overloaded: overloadRight || reading.peakRightDB >= 0.0
            )
        }
    }

    private func channelColumn(label: String, rmsDB: Double, peakDB: Double, overloaded: Bool) -> some View {
        VStack(spacing: 4) {
            Circle()
                .fill(overloaded ? Color.red : Color.white.opacity(0.12))
                .frame(width: 8, height: 8)

            ZStack(alignment: .bottom) {
                RoundedRectangle(cornerRadius: 3)
                    .fill(Color.black.opacity(0.55))
                    .frame(width: 13, height: height)

                // RMS Bar
                RoundedRectangle(cornerRadius: 2.5)
                    .fill(
                        LinearGradient(
                            colors: [
                                Color(red: 0.16, green: 0.80, blue: 0.42),
                                Color(red: 0.95, green: 0.78, blue: 0.18),
                                Color(red: 0.96, green: 0.24, blue: 0.24)
                            ],
                            startPoint: .bottom,
                            endPoint: .top
                        )
                    )
                    .frame(width: 11, height: max(0, height * normalized(rmsDB)))

                // Peak Hold Line
                if peakDB > minDB + 0.5 {
                    Rectangle()
                        .fill(peakDB >= 0.0 ? Color.red : Color.white)
                        .frame(width: 13, height: 2)
                        .offset(y: -min(height - 2, max(0, height * normalized(peakDB) - 1)))
                }

                // 0 dBFS clip reference tick
                Rectangle()
                    .fill(Color.red.opacity(0.75))
                    .frame(width: 13, height: 1)
                    .offset(y: -(height * normalized(0.0)))

                // -6 dBFS headroom reference tick
                Rectangle()
                    .fill(Color.yellow.opacity(0.65))
                    .frame(width: 13, height: 1)
                    .offset(y: -(height * normalized(-6.0)))
            }
            .frame(width: 13, height: height)

            Text(label)
                .font(.system(size: 9, weight: .black, design: .monospaced))
                .foregroundStyle(Color(white: 0.70))
        }
    }
}
