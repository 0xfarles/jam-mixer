import Foundation
import CoreAudio
import AudioToolbox

public struct AudioOutputDeviceDescriptor: Identifiable, Equatable, Sendable {
    public let uid: String
    public let name: String
    public let outputChannelCount: Int
    public let nominalSampleRate: Double
    public let isAlive: Bool

    public var id: String { uid }

    public init(
        uid: String,
        name: String,
        outputChannelCount: Int,
        nominalSampleRate: Double,
        isAlive: Bool = true
    ) {
        self.uid = uid
        self.name = name
        self.outputChannelCount = outputChannelCount
        self.nominalSampleRate = nominalSampleRate
        self.isAlive = isAlive
    }

    public var isBlackHole2ch: Bool {
        let lowerName = name.lowercased()
        let lowerUID = uid.lowercased()
        return lowerName.contains("blackhole 2ch") || lowerUID.contains("blackhole2ch")
    }

    public var isBlackHoleFamily: Bool {
        name.lowercased().contains("blackhole") || uid.lowercased().contains("blackhole")
    }

    public var isCompatible48kStereo: Bool {
        isAlive && outputChannelCount >= 2 && abs(nominalSampleRate - AudioConstants.sampleRateDouble) <= 0.5
    }

    public var summaryLabel: String {
        let rateStr = String(format: "%.1f kHz", nominalSampleRate / 1000.0)
        let suffix = isBlackHole2ch ? " · Recommended (A2A)" : ""
        return "\(name) (\(outputChannelCount) ch · \(rateStr))\(suffix)"
    }
}

public enum AudioOutputError: Error, LocalizedError, Equatable, Sendable {
    case noDeviceSelected
    case deviceNotFound(uid: String)
    case deviceNotAlive(name: String)
    case insufficientOutputChannels(name: String, found: Int)
    case sampleRateMismatch(name: String, foundHz: Double, requiredHz: Int)
    case coreAudioFailure(step: String, status: Int32)

    public var errorDescription: String? {
        switch self {
        case .noDeviceSelected:
            return "No hardware output selected. Choose BlackHole 2ch explicitly before arming output."
        case .deviceNotFound(let uid):
            return "Selected output device (\(uid)) is missing or disconnected. Output disarmed; no fallback speaker substituted."
        case .deviceNotAlive(let name):
            return "Output device '\(name)' is offline. Output disarmed; no fallback speaker substituted."
        case .insufficientOutputChannels(let name, let found):
            return "Output device '\(name)' exposes \(found) output channel(s); requires stereo (2+ ch)."
        case .sampleRateMismatch(let name, let foundHz, let requiredHz):
            return "'\(name)' is at \(Int(foundHz.rounded())) Hz (requires \(requiredHz) Hz in Audio MIDI Setup). System audio settings were left untouched; output disarmed."
        case .coreAudioFailure(let step, let status):
            return "Core Audio failed during \(step) (OSStatus \(status)). Output disarmed; no fallback speaker substituted."
        }
    }
}

public protocol AudioOutputBackend: AnyObject {
    func availableOutputDevices() -> [AudioOutputDeviceDescriptor]
    func startOutput(
        deviceUID: String,
        engine: MixEngine,
        onUnexpectedDisconnect: @escaping @Sendable (String) -> Void
    ) throws
    func stopOutput()
    var isRunningHardwareOutput: Bool { get }
    var activeDeviceUID: String? { get }
}

// Pure C-compatible render callback for AUHAL output bus 0.
// Zero allocations, zero locks, zero file I/O, zero logging.
private let auhalOutputRenderCallback: AURenderCallback = {
    inRefCon,
    _,
    _,
    _,
    inNumberFrames,
    ioData -> OSStatus in

    guard let bufferListPtr = ioData else {
        return noErr
    }
    let abl = UnsafeMutableAudioBufferListPointer(bufferListPtr)
    let frames = Int(inNumberFrames)

    guard abl.count >= 2,
          let leftRaw = abl[0].mData,
          let rightRaw = abl[1].mData else {
        for idx in 0..<abl.count {
            if let ptr = abl[idx].mData {
                memset(ptr, 0, Int(abl[idx].mDataByteSize))
            }
        }
        return noErr
    }

    let engine = Unmanaged<MixEngine>.fromOpaque(inRefCon).takeUnretainedValue()
    let leftPtr = leftRaw.assumingMemoryBound(to: Float.self)
    let rightPtr = rightRaw.assumingMemoryBound(to: Float.self)
    engine.processAudio(outputLeft: leftPtr, outputRight: rightPtr, frameCount: frames)
    return noErr
}

/// Real Core Audio HAL output backend.
/// - Strictly output-only (AUHAL input scope explicitly disabled; never touches microphones).
/// - Strictly bound by explicit device UID (never reads/writes system default output or substitutes speakers).
/// - Never mutates hardware sample rates or system audio routes.
public final class CoreAudioHALOutputBackend: AudioOutputBackend {
    private struct ActiveHardwareEntry {
        let deviceID: AudioDeviceID
        let descriptor: AudioOutputDeviceDescriptor
    }

    private let listenerQueue = DispatchQueue(label: "com.daniel.jam-mixer.coreaudio-listener")
    private var audioUnit: AudioComponentInstance?
    private var retainedEngine: MixEngine?
    private var activeDeviceID: AudioDeviceID?
    public private(set) var activeDeviceUID: String?

    private var deviceListListenerBlock: AudioObjectPropertyListenerBlock?
    private var deviceAliveListenerBlock: AudioObjectPropertyListenerBlock?
    private var deviceRateListenerBlock: AudioObjectPropertyListenerBlock?

    public init() {}

    deinit {
        stopOutput()
    }

    public var isRunningHardwareOutput: Bool {
        audioUnit != nil
    }

    public func availableOutputDevices() -> [AudioOutputDeviceDescriptor] {
        enumerateHardwareEntries().map(\.descriptor)
    }

    public func startOutput(
        deviceUID: String,
        engine: MixEngine,
        onUnexpectedDisconnect: @escaping @Sendable (String) -> Void
    ) throws {
        stopOutput()

        let entries = enumerateHardwareEntries()
        guard let target = entries.first(where: { $0.descriptor.uid == deviceUID }) else {
            throw AudioOutputError.deviceNotFound(uid: deviceUID)
        }

        let desc = target.descriptor
        guard desc.isAlive else {
            throw AudioOutputError.deviceNotAlive(name: desc.name)
        }
        guard desc.outputChannelCount >= AudioConstants.channelCount else {
            throw AudioOutputError.insufficientOutputChannels(name: desc.name, found: desc.outputChannelCount)
        }
        guard abs(desc.nominalSampleRate - AudioConstants.sampleRateDouble) <= 0.5 else {
            throw AudioOutputError.sampleRateMismatch(
                name: desc.name,
                foundHz: desc.nominalSampleRate,
                requiredHz: AudioConstants.sampleRate
            )
        }

        var compDesc = AudioComponentDescription(
            componentType: kAudioUnitType_Output,
            componentSubType: kAudioUnitSubType_HALOutput,
            componentManufacturer: kAudioUnitManufacturer_Apple,
            componentFlags: 0,
            componentFlagsMask: 0
        )

        guard let component = AudioComponentFindNext(nil, &compDesc) else {
            throw AudioOutputError.coreAudioFailure(step: "AudioComponentFindNext(HALOutput)", status: -1)
        }

        var rawUnit: AudioComponentInstance?
        var status = AudioComponentInstanceNew(component, &rawUnit)
        guard status == noErr, let unit = rawUnit else {
            throw AudioOutputError.coreAudioFailure(step: "AudioComponentInstanceNew", status: status)
        }

        var succeeded = false
        defer {
            if !succeeded {
                AudioComponentInstanceDispose(unit)
            }
        }

        // Explicitly disable input bus 1 (never open any microphone or input stream in Milestone 1).
        var disableInput: UInt32 = 0
        status = AudioUnitSetProperty(
            unit,
            kAudioOutputUnitProperty_EnableIO,
            kAudioUnitScope_Input,
            1,
            &disableInput,
            UInt32(MemoryLayout<UInt32>.size)
        )
        guard status == noErr else {
            throw AudioOutputError.coreAudioFailure(step: "Disable AUHAL Input Scope", status: status)
        }

        // Enable output bus 0.
        var enableOutput: UInt32 = 1
        status = AudioUnitSetProperty(
            unit,
            kAudioOutputUnitProperty_EnableIO,
            kAudioUnitScope_Output,
            0,
            &enableOutput,
            UInt32(MemoryLayout<UInt32>.size)
        )
        guard status == noErr else {
            throw AudioOutputError.coreAudioFailure(step: "Enable AUHAL Output Scope", status: status)
        }

        // Bind strictly to the chosen AudioDeviceID BEFORE initialize/start so default speakers are never touched.
        var targetDeviceID = target.deviceID
        status = AudioUnitSetProperty(
            unit,
            kAudioOutputUnitProperty_CurrentDevice,
            kAudioUnitScope_Global,
            0,
            &targetDeviceID,
            UInt32(MemoryLayout<AudioDeviceID>.size)
        )
        guard status == noErr else {
            throw AudioOutputError.coreAudioFailure(step: "Bind AUHAL CurrentDevice", status: status)
        }

        // Configure 48 kHz 2-channel non-interleaved Float32 stream format on input side of output bus 0.
        var streamFormat = AudioStreamBasicDescription(
            mSampleRate: AudioConstants.sampleRateDouble,
            mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked | kAudioFormatFlagIsNonInterleaved,
            mBytesPerPacket: 4,
            mFramesPerPacket: 1,
            mBytesPerFrame: 4,
            mChannelsPerFrame: 2,
            mBitsPerChannel: 32,
            mReserved: 0
        )
        status = AudioUnitSetProperty(
            unit,
            kAudioUnitProperty_StreamFormat,
            kAudioUnitScope_Input,
            0,
            &streamFormat,
            UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
        )
        guard status == noErr else {
            throw AudioOutputError.coreAudioFailure(step: "Set 48 kHz Stereo Float32 StreamFormat", status: status)
        }

        self.retainedEngine = engine
        var callbackStruct = AURenderCallbackStruct(
            inputProc: auhalOutputRenderCallback,
            inputProcRefCon: Unmanaged.passUnretained(engine).toOpaque()
        )
        status = AudioUnitSetProperty(
            unit,
            kAudioUnitProperty_SetRenderCallback,
            kAudioUnitScope_Input,
            0,
            &callbackStruct,
            UInt32(MemoryLayout<AURenderCallbackStruct>.size)
        )
        guard status == noErr else {
            self.retainedEngine = nil
            throw AudioOutputError.coreAudioFailure(step: "Set AUHAL RenderCallback", status: status)
        }

        status = AudioUnitInitialize(unit)
        guard status == noErr else {
            self.retainedEngine = nil
            throw AudioOutputError.coreAudioFailure(step: "AudioUnitInitialize", status: status)
        }

        status = AudioOutputUnitStart(unit)
        guard status == noErr else {
            AudioUnitUninitialize(unit)
            self.retainedEngine = nil
            throw AudioOutputError.coreAudioFailure(step: "AudioOutputUnitStart", status: status)
        }

        succeeded = true
        self.audioUnit = unit
        self.activeDeviceID = target.deviceID
        self.activeDeviceUID = desc.uid
        installPropertyWatchers(
            deviceID: target.deviceID,
            deviceUID: desc.uid,
            deviceName: desc.name,
            onUnexpectedDisconnect: onUnexpectedDisconnect
        )
    }

    public func stopOutput() {
        removePropertyWatchers()
        if let unit = audioUnit {
            AudioOutputUnitStop(unit)
            AudioUnitUninitialize(unit)
            AudioComponentInstanceDispose(unit)
        }
        audioUnit = nil
        activeDeviceID = nil
        activeDeviceUID = nil
        retainedEngine = nil
    }

    // MARK: - Core Audio Read-Only Enumeration & Watchers

    private func installPropertyWatchers(
        deviceID: AudioDeviceID,
        deviceUID: String,
        deviceName: String,
        onUnexpectedDisconnect: @escaping @Sendable (String) -> Void
    ) {
        var devicesAddr = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDevices,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        let listBlock: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            guard let self else { return }
            let stillPresent = self.enumerateHardwareEntries().contains {
                $0.descriptor.uid == deviceUID && $0.descriptor.isAlive
            }
            if !stillPresent {
                onUnexpectedDisconnect(
                    "Output device '\(deviceName)' disconnected. Output disarmed; no fallback speaker substituted."
                )
            }
        }
        self.deviceListListenerBlock = listBlock
        AudioObjectAddPropertyListenerBlock(
            AudioObjectID(kAudioObjectSystemObject),
            &devicesAddr,
            listenerQueue,
            listBlock
        )

        var aliveAddr = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyDeviceIsAlive,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        let aliveBlock: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            guard let self else { return }
            if !Self.readDeviceIsAlive(deviceID) {
                _ = self
                onUnexpectedDisconnect(
                    "Output device '\(deviceName)' became offline. Output disarmed; no fallback speaker substituted."
                )
            }
        }
        self.deviceAliveListenerBlock = aliveBlock
        AudioObjectAddPropertyListenerBlock(deviceID, &aliveAddr, listenerQueue, aliveBlock)

        var rateAddr = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyNominalSampleRate,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        let rateBlock: AudioObjectPropertyListenerBlock = { _, _ in
            let currentHz = Self.readNominalSampleRate(deviceID)
            if abs(currentHz - AudioConstants.sampleRateDouble) > 0.5 {
                onUnexpectedDisconnect(
                    "Output device '\(deviceName)' changed sample rate to \(Int(currentHz.rounded())) Hz (requires 48,000 Hz). Output disarmed."
                )
            }
        }
        self.deviceRateListenerBlock = rateBlock
        AudioObjectAddPropertyListenerBlock(deviceID, &rateAddr, listenerQueue, rateBlock)
    }

    private func removePropertyWatchers() {
        if let listBlock = deviceListListenerBlock {
            var devicesAddr = AudioObjectPropertyAddress(
                mSelector: kAudioHardwarePropertyDevices,
                mScope: kAudioObjectPropertyScopeGlobal,
                mElement: kAudioObjectPropertyElementMain
            )
            AudioObjectRemovePropertyListenerBlock(
                AudioObjectID(kAudioObjectSystemObject),
                &devicesAddr,
                listenerQueue,
                listBlock
            )
            deviceListListenerBlock = nil
        }

        if let devID = activeDeviceID {
            if let aliveBlock = deviceAliveListenerBlock {
                var aliveAddr = AudioObjectPropertyAddress(
                    mSelector: kAudioDevicePropertyDeviceIsAlive,
                    mScope: kAudioObjectPropertyScopeGlobal,
                    mElement: kAudioObjectPropertyElementMain
                )
                AudioObjectRemovePropertyListenerBlock(devID, &aliveAddr, listenerQueue, aliveBlock)
                deviceAliveListenerBlock = nil
            }
            if let rateBlock = deviceRateListenerBlock {
                var rateAddr = AudioObjectPropertyAddress(
                    mSelector: kAudioDevicePropertyNominalSampleRate,
                    mScope: kAudioObjectPropertyScopeGlobal,
                    mElement: kAudioObjectPropertyElementMain
                )
                AudioObjectRemovePropertyListenerBlock(devID, &rateAddr, listenerQueue, rateBlock)
                deviceRateListenerBlock = nil
            }
        }
    }

    private func enumerateHardwareEntries() -> [ActiveHardwareEntry] {
        var propAddress = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDevices,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )

        var dataSize: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(
            AudioObjectID(kAudioObjectSystemObject),
            &propAddress,
            0,
            nil,
            &dataSize
        ) == noErr, dataSize > 0 else {
            return []
        }

        let count = Int(dataSize) / MemoryLayout<AudioDeviceID>.size
        guard count > 0 else { return [] }

        var deviceIDs = [AudioDeviceID](repeating: 0, count: count)
        guard AudioObjectGetPropertyData(
            AudioObjectID(kAudioObjectSystemObject),
            &propAddress,
            0,
            nil,
            &dataSize,
            &deviceIDs
        ) == noErr else {
            return []
        }

        var results: [ActiveHardwareEntry] = []
        for id in deviceIDs {
            let outChannels = Self.readOutputChannelCount(id)
            guard outChannels > 0 else { continue }
            guard let uid = Self.readStringProperty(id, selector: kAudioDevicePropertyDeviceUID),
                  !uid.isEmpty else { continue }
            let name = Self.readStringProperty(id, selector: kAudioObjectPropertyName) ?? uid
            let rate = Self.readNominalSampleRate(id)
            let alive = Self.readDeviceIsAlive(id)

            results.append(
                ActiveHardwareEntry(
                    deviceID: id,
                    descriptor: AudioOutputDeviceDescriptor(
                        uid: uid,
                        name: name,
                        outputChannelCount: outChannels,
                        nominalSampleRate: rate,
                        isAlive: alive
                    )
                )
            )
        }

        results.sort { lhs, rhs in
            if lhs.descriptor.isBlackHole2ch != rhs.descriptor.isBlackHole2ch {
                return lhs.descriptor.isBlackHole2ch
            }
            if lhs.descriptor.isBlackHoleFamily != rhs.descriptor.isBlackHoleFamily {
                return lhs.descriptor.isBlackHoleFamily
            }
            return lhs.descriptor.name.localizedCaseInsensitiveCompare(rhs.descriptor.name) == .orderedAscending
        }
        return results
    }

    private static func readOutputChannelCount(_ deviceID: AudioDeviceID) -> Int {
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyStreamConfiguration,
            mScope: kAudioObjectPropertyScopeOutput,
            mElement: kAudioObjectPropertyElementMain
        )
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(deviceID, &addr, 0, nil, &size) == noErr, size > 0 else {
            return 0
        }

        let rawPtr = UnsafeMutableRawPointer.allocate(
            byteCount: Int(size),
            alignment: MemoryLayout<AudioBufferList>.alignment
        )
        defer { rawPtr.deallocate() }

        let ablPtr = rawPtr.assumingMemoryBound(to: AudioBufferList.self)
        guard AudioObjectGetPropertyData(deviceID, &addr, 0, nil, &size, ablPtr) == noErr else {
            return 0
        }

        let buffers = UnsafeMutableAudioBufferListPointer(ablPtr)
        var total = 0
        for buf in buffers {
            total += Int(buf.mNumberChannels)
        }
        return total
    }

    private static func readStringProperty(_ deviceID: AudioDeviceID, selector: AudioObjectPropertySelector) -> String? {
        var addr = AudioObjectPropertyAddress(
            mSelector: selector,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var cfStr: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        let status = withUnsafeMutablePointer(to: &cfStr) { ptr in
            AudioObjectGetPropertyData(deviceID, &addr, 0, nil, &size, ptr)
        }
        guard status == noErr, let unmanaged = cfStr else {
            return nil
        }
        return unmanaged.takeRetainedValue() as String
    }

    private static func readNominalSampleRate(_ deviceID: AudioDeviceID) -> Double {
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyNominalSampleRate,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var rate: Float64 = 0.0
        var size = UInt32(MemoryLayout<Float64>.size)
        guard AudioObjectGetPropertyData(deviceID, &addr, 0, nil, &size, &rate) == noErr else {
            return 0.0
        }
        return rate
    }

    private static func readDeviceIsAlive(_ deviceID: AudioDeviceID) -> Bool {
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyDeviceIsAlive,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var alive: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        guard AudioObjectGetPropertyData(deviceID, &addr, 0, nil, &size, &alive) == noErr else {
            return false
        }
        return alive != 0
    }
}

/// High-level output session controller enforcing Jam Mixer's routing safety rules:
/// 1. Starts disarmed on launch (no audio sent to any hardware or virtual device).
/// 2. Only auto-highlights BlackHole 2ch in the picker if installed; never auto-selects built-in speakers/headphones.
/// 3. Refuses invalid/missing/non-48 kHz devices with a clear status message and zero fallback substitution.
/// 4. Optionally runs an internal 48 kHz offline preview clock while disarmed so meters and Give Me Space can be exercised without hardware.
public final class OutputSessionController: @unchecked Sendable {
    public let engine: MixEngine
    public let backend: AudioOutputBackend

    public private(set) var devices: [AudioOutputDeviceDescriptor] = []
    public private(set) var selectedDeviceUID: String?
    public private(set) var isArmed: Bool = false
    public private(set) var statusMessage: String
    public private(set) var isErrorStatus: Bool = false

    public var onStateChange: (() -> Void)?

    // Optional offline 48 kHz meter clock (active only when enabled AND output is disarmed)
    private let enableOfflinePreviewWhenDisarmed: Bool
    private let offlineClockQueue = DispatchQueue(label: "com.daniel.jam-mixer.offline-clock")
    private var offlineTimer: DispatchSourceTimer?
    private var offlineScratchL = [Float](repeating: 0.0, count: 480)
    private var offlineScratchR = [Float](repeating: 0.0, count: 480)
    public private(set) var isOfflinePreviewRunning: Bool = false

    public init(
        engine: MixEngine,
        backend: AudioOutputBackend = CoreAudioHALOutputBackend(),
        enableOfflinePreviewWhenDisarmed: Bool = false
    ) {
        self.engine = engine
        self.backend = backend
        self.enableOfflinePreviewWhenDisarmed = enableOfflinePreviewWhenDisarmed
        self.devices = backend.availableOutputDevices()

        if let blackHole = self.devices.first(where: { $0.isBlackHole2ch }) {
            self.selectedDeviceUID = blackHole.uid
            self.statusMessage = "Output disarmed · Ready to arm \(blackHole.name) (48 kHz stereo)"
        } else {
            // Never pre-select speakers or headphones when BlackHole 2ch is absent.
            self.selectedDeviceUID = nil
            self.statusMessage = "Output disarmed · Select BlackHole 2ch explicitly (offline meter preview active)"
        }

        if enableOfflinePreviewWhenDisarmed {
            startOfflinePreviewClockIfDisarmed()
        }
    }

    deinit {
        stopOfflinePreviewClock()
        backend.stopOutput()
    }

    public var selectedDevice: AudioOutputDeviceDescriptor? {
        guard let uid = selectedDeviceUID else { return nil }
        return devices.first(where: { $0.uid == uid })
    }

    public func refreshDevices() {
        devices = backend.availableOutputDevices()
        if !isArmed, selectedDeviceUID == nil, let blackHole = devices.first(where: { $0.isBlackHole2ch }) {
            selectedDeviceUID = blackHole.uid
            if !isErrorStatus {
                statusMessage = "Output disarmed · Ready to arm \(blackHole.name) (48 kHz stereo)"
            }
        }
        if isArmed, let activeUID = selectedDeviceUID {
            let stillValid = devices.contains { $0.uid == activeUID && $0.isCompatible48kStereo }
            if !stillValid {
                handleUnexpectedDisconnect(
                    reason: "Selected output device (\(activeUID)) is no longer available at 48 kHz stereo. Output disarmed; no fallback speaker substituted."
                )
                return
            }
        }
        onStateChange?()
    }

    public func selectDevice(uid: String?) {
        let wasArmed = isArmed
        if wasArmed {
            disarm(customMessage: nil)
        }
        selectedDeviceUID = uid
        isErrorStatus = false
        if let dev = selectedDevice {
            if dev.isBlackHole2ch {
                statusMessage = "Output disarmed · Selected \(dev.name) (click Arm Output to transmit)"
            } else {
                statusMessage = "Output disarmed · Selected '\(dev.name)' (caution: non-BlackHole device; keep room monitoring on FM9/Studio)"
            }
        } else {
            statusMessage = "Output disarmed · Offline 48 kHz preview mode (no hardware output)"
        }
        onStateChange?()
    }

    @discardableResult
    public func armOutput( resumeOfflineClockOnFailure: Bool = false ) -> Bool {
        devices = backend.availableOutputDevices()
        guard let uid = selectedDeviceUID, !uid.isEmpty else {
            isArmed = false
            isErrorStatus = true
            statusMessage = AudioOutputError.noDeviceSelected.localizedDescription
            onStateChange?()
            return false
        }

        stopOfflinePreviewClock()

        do {
            try backend.startOutput(deviceUID: uid, engine: engine) { [weak self] reason in
                if Thread.isMainThread {
                    self?.handleUnexpectedDisconnect(reason: reason)
                } else {
                    DispatchQueue.main.async {
                        self?.handleUnexpectedDisconnect(reason: reason)
                    }
                }
            }
            isArmed = true
            isErrorStatus = false
            let name = selectedDevice?.name ?? uid
            statusMessage = "Armed · Sending 48 kHz stereo mix to \(name) (app room monitor OFF)"
            onStateChange?()
            return true
        } catch {
            backend.stopOutput()
            isArmed = false
            isErrorStatus = true
            statusMessage = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            if resumeOfflineClockOnFailure {
                startOfflinePreviewClockIfDisarmed()
            }
            onStateChange?()
            return false
        }
    }

    public func disarm(
        customMessage: String? = "Output disarmed · Hardware output silent",
        resumeOfflineClock: Bool? = nil
    ) {
        backend.stopOutput()
        isArmed = false
        if let customMessage {
            isErrorStatus = false
            statusMessage = customMessage
        }
        if resumeOfflineClock ?? enableOfflinePreviewWhenDisarmed {
            startOfflinePreviewClockIfDisarmed()
        }
        onStateChange?()
    }

    private func handleUnexpectedDisconnect(reason: String) {
        backend.stopOutput()
        isArmed = false
        isErrorStatus = true
        statusMessage = reason
        if enableOfflinePreviewWhenDisarmed {
            startOfflinePreviewClockIfDisarmed()
        }
        onStateChange?()
    }

    // MARK: - Offline 48 kHz Preview Clock (Meters-Only When Disarmed)

    public func startOfflinePreviewClockIfDisarmed() {
        guard !isArmed, offlineTimer == nil else { return }
        isOfflinePreviewRunning = true
        let timer = DispatchSource.makeTimerSource(queue: offlineClockQueue)
        // 10 ms period = 480 frames @ 48,000 Hz
        timer.schedule(deadline: .now() + .milliseconds(10), repeating: .milliseconds(10), leeway: .milliseconds(2))
        timer.setEventHandler { [weak self] in
            guard let self, !self.isArmed else { return }
            self.offlineScratchL.withUnsafeMutableBufferPointer { lBuf in
                self.offlineScratchR.withUnsafeMutableBufferPointer { rBuf in
                    self.engine.processAudio(
                        outputLeft: lBuf.baseAddress!,
                        outputRight: rBuf.baseAddress!,
                        frameCount: 480
                    )
                }
            }
        }
        offlineTimer = timer
        timer.resume()
    }

    public func stopOfflinePreviewClock() {
        isOfflinePreviewRunning = false
        offlineTimer?.cancel()
        offlineTimer = nil
    }
}
