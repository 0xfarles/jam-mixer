import SwiftUI
import AppKit
import JamMixerCore

@main
struct JamMixerMain {
    static func main() {
        let args = CommandLine.arguments
        if let snapIdx = args.firstIndex(of: "--render-screenshot"), snapIdx + 1 < args.count {
            let outputPath = args[snapIdx + 1]
            MainActor.assumeIsolated {
                do {
                    try renderSnapshotPNG(to: outputPath, arguments: args)
                    exit(0)
                } catch {
                    fputs("Failed to render screenshot: \(error)\n", stderr)
                    exit(1)
                }
            }
        }

        JamMixerApplication.main()
    }

    @MainActor
    private static func renderSnapshotPNG(to outputPath: String, arguments: [String]) throws {
        _ = NSApplication.shared
        NSApp.setActivationPolicy(.accessory)

        let engine = MixEngine()
        let vm = MixerViewModel(engine: engine, enableLiveTimers: false)

        let defaultBase = URL(fileURLWithPath: MixerViewModel.defaultWalkFixtureDirectory, isDirectory: true)
        let halfURL = defaultBase.appendingPathComponent("half.wav")
        let padURL = defaultBase.appendingPathComponent("pad.wav")

        if FileManager.default.fileExists(atPath: halfURL.path),
           FileManager.default.fileExists(atPath: padURL.path) {
            vm.loadWalkStandInPair(autoPlay: true)
        } else {
            vm.loadSimulatedPair(autoPlay: true)
        }

        // Advance 1.25 s of 48 kHz audio, holding Give Me Space for the last 250 ms so the UI shows live meters & active ducking.
        _ = engine.renderOffline(frameCount: 48_000)
        vm.setGiveMeSpaceButtonHeld(true)
        _ = engine.renderOffline(frameCount: 12_000) // 250 ms into a 500 ms -12 dB ramp -> -6.0 dB live offset
        vm.refreshTelemetry()

        let rect = NSRect(x: 0, y: 0, width: 1040, height: 710)
        let content = MixerView(viewModel: vm)
            .frame(width: rect.width, height: rect.height)
            .environment(\.colorScheme, .dark)

        let window = NSWindow(
            contentRect: rect,
            styleMask: [.titled, .closable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.appearance = NSAppearance(named: .darkAqua)
        window.title = "Jam Mixer — Guitar + Groove Lab → BlackHole 2ch"

        let hostingView = NSHostingView(rootView: content)
        hostingView.frame = rect
        hostingView.appearance = NSAppearance(named: .darkAqua)
        window.contentView = hostingView
        hostingView.layoutSubtreeIfNeeded()
        RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.08))
        hostingView.layoutSubtreeIfNeeded()

        guard let rep = hostingView.bitmapImageRepForCachingDisplay(in: hostingView.bounds) else {
            throw NSError(domain: "JamMixerSnapshot", code: 1, userInfo: [
                NSLocalizedDescriptionKey: "Failed to create bitmapImageRepForCachingDisplay"
            ])
        }
        hostingView.cacheDisplay(in: hostingView.bounds, to: rep)

        guard let pngData = rep.representation(using: .png, properties: [:]) else {
            throw NSError(domain: "JamMixerSnapshot", code: 2, userInfo: [
                NSLocalizedDescriptionKey: "Failed to encode PNG data"
            ])
        }

        let outURL = URL(fileURLWithPath: outputPath)
        try FileManager.default.createDirectory(
            at: outURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try pngData.write(to: outURL)
    }
}

struct JamMixerApplication: App {
    @NSApplicationDelegateAdaptor(AppLifecycleDelegate.self) private var appDelegate
    @StateObject private var viewModel = JamMixerApplication.makeInitialViewModel()

    var body: some Scene {
        WindowGroup("Jam Mixer — Guitar + Groove Lab → BlackHole 2ch") {
            MixerView(viewModel: viewModel)
                .onAppear {
                    appDelegate.bind(viewModel: viewModel)
                }
        }
        .defaultSize(width: 1040, height: 710)
    }

    @MainActor
    private static func makeInitialViewModel() -> MixerViewModel {
        let vm = MixerViewModel()
        let args = CommandLine.arguments

        if args.contains("--load-walk-demo") {
            vm.loadWalkStandInPair(autoPlay: false)
        } else if args.contains("--load-sim-demo") {
            vm.loadSimulatedPair(autoPlay: false)
        }

        if let gtrIdx = args.firstIndex(of: "--guitar-wav"), gtrIdx + 1 < args.count {
            vm.loadWAV(url: URL(fileURLWithPath: args[gtrIdx + 1]), for: .guitar, autoPlay: false)
        }
        if let gdeIdx = args.firstIndex(of: "--guide-wav"), gdeIdx + 1 < args.count {
            vm.loadWAV(url: URL(fileURLWithPath: args[gdeIdx + 1]), for: .guide, autoPlay: false)
        }
        return vm
    }
}

@MainActor
final class AppLifecycleDelegate: NSObject, NSApplicationDelegate {
    private weak var viewModel: MixerViewModel?
    private var keyDownMonitor: Any?
    private var keyUpMonitor: Any?

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Ensure `swift run JamMixerApp` gets regular foreground window & keyboard focus without needing Xcode.
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
    }

    func applicationWillResignActive(_ notification: Notification) {
        viewModel?.handleFocusLost()
    }

    func applicationWillTerminate(_ notification: Notification) {
        viewModel?.handleFocusLost()
        viewModel?.outputSession.disarm()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        true
    }

    func bind(viewModel: MixerViewModel) {
        self.viewModel = viewModel
        guard keyDownMonitor == nil else { return }

        // Hold Spacebar anywhere in the window (outside text inputs) for "Give me space".
        keyDownMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard event.keyCode == 49 else { return event } // Spacebar
            if let responder = event.window?.firstResponder, responder is NSTextView {
                return event
            }
            if !event.isARepeat {
                self?.viewModel?.setGiveMeSpaceKeyHeld(true)
            }
            return nil
        }

        keyUpMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyUp) { [weak self] event in
            guard event.keyCode == 49 else { return event }
            if let responder = event.window?.firstResponder, responder is NSTextView {
                return event
            }
            self?.viewModel?.setGiveMeSpaceKeyHeld(false)
            return nil
        }
    }
}
