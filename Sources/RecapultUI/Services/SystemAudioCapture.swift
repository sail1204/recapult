import CoreAudio
import CoreML
import AppKit
@preconcurrency import WhisperKit
import AVFoundation

// MARK: - MeetingAudioCapture
// Uses CATapDescription + AudioHardwareCreateProcessTap (macOS 14.2+, CoreAudio) to
// intercept audio from meeting apps without Screen Recording permission. Combines the
// process tap + microphone into a private aggregate device whose ID is passed to
// AudioStreamTranscriber so WhisperKit receives a single real-time mixed stream.

@MainActor
public final class MeetingAudioCapture {

    public static let knownMeetingApps: [(bundleID: String, name: String)] = [
        ("us.zoom.xos",             "Zoom"),
        ("com.microsoft.teams2",    "Teams"),
        ("com.microsoft.teams",     "Teams"),
        ("com.cisco.webexmeetings", "Webex"),
        ("com.apple.FaceTime",      "FaceTime"),
    ]

    private var tapID: AudioObjectID = AudioObjectID(kAudioObjectUnknown)
    private var aggregateDeviceID: AudioDeviceID = AudioObjectID(kAudioObjectUnknown)

    /// Names of known meeting apps currently running on this Mac.
    public static func detectedMeetingApps() -> [String] {
        let running = NSWorkspace.shared.runningApplications
        var seen = Set<String>()
        return knownMeetingApps.compactMap { entry in
            guard running.contains(where: { $0.bundleIdentifier == entry.bundleID }),
                  seen.insert(entry.name).inserted else { return nil }
            return entry.name
        }
    }

    // MARK: - Setup (macOS 14.2+)

    /// Creates a CoreAudio process tap on running meeting apps (or a global tap if none
    /// detected), then wraps it with the default mic into a private aggregate input device.
    /// Returns the aggregate AudioDeviceID for use as the recording input.
    @available(macOS 14.2, *)
    public func createAggregateInputDevice() throws -> AudioDeviceID {
        // 1. Map running meeting app PIDs → CoreAudio process object IDs
        let meetingPIDs: [pid_t] = NSWorkspace.shared.runningApplications.compactMap { app in
            guard Self.knownMeetingApps.contains(where: { $0.bundleID == app.bundleIdentifier })
            else { return nil }
            return app.processIdentifier
        }
        let processObjectIDs = audioObjectIDs(forPIDs: meetingPIDs)

        // 2. Build CATapDescription — specific apps if detected, else global tap
        let tap: CATapDescription
        if processObjectIDs.isEmpty {
            let selfIDs = audioObjectIDs(forPIDs: [ProcessInfo.processInfo.processIdentifier])
            tap = CATapDescription(stereoGlobalTapButExcludeProcesses: selfIDs)
        } else {
            tap = CATapDescription(stereoMixdownOfProcesses: processObjectIDs)
        }
        tap.name = "Recapult Tap"
        tap.muteBehavior = .unmuted

        // 3. Create the process tap
        var newTapID = AudioObjectID(kAudioObjectUnknown)
        let tapStatus = AudioHardwareCreateProcessTap(tap, &newTapID)
        guard tapStatus == noErr else {
            throw MeetingCaptureError.tapCreationFailed(tapStatus)
        }
        tapID = newTapID

        // 4. Read tap UID (needed in aggregate device dict as kAudioSubTapUIDKey)
        guard let tapUID = stringProperty(kAudioTapPropertyUID, object: tapID) else {
            AudioHardwareDestroyProcessTap(tapID)
            tapID = AudioObjectID(kAudioObjectUnknown)
            throw MeetingCaptureError.tapUIDUnavailable
        }

        // 5. Read default mic UID
        let micUID = defaultInputDeviceUID() ?? ""

        // 6. Create private aggregate device: mic sub-device + tap
        let aggDict: [String: Any] = [
            kAudioAggregateDeviceNameKey:          "Recapult Meeting",
            kAudioAggregateDeviceUIDKey:           "com.recapult.meeting-\(UUID().uuidString)",
            kAudioAggregateDeviceIsPrivateKey:     true,
            kAudioAggregateDeviceTapAutoStartKey:  true,
            kAudioAggregateDeviceSubDeviceListKey: [[kAudioSubDeviceUIDKey: micUID]],
            kAudioAggregateDeviceTapListKey: [
                [kAudioSubTapDriftCompensationKey: true,
                 kAudioSubTapUIDKey:               tapUID]
            ],
        ]
        var aggID: AudioDeviceID = 0
        let aggStatus = AudioHardwareCreateAggregateDevice(aggDict as CFDictionary, &aggID)
        guard aggStatus == noErr else {
            AudioHardwareDestroyProcessTap(tapID)
            tapID = AudioObjectID(kAudioObjectUnknown)
            throw MeetingCaptureError.aggregateDeviceFailed(aggStatus)
        }
        aggregateDeviceID = aggID
        return aggID
    }

    // MARK: - Teardown

    @available(macOS 14.2, *)
    public func cleanup() {
        if aggregateDeviceID != AudioObjectID(kAudioObjectUnknown) {
            AudioHardwareDestroyAggregateDevice(aggregateDeviceID)
            aggregateDeviceID = AudioObjectID(kAudioObjectUnknown)
        }
        if tapID != AudioObjectID(kAudioObjectUnknown) {
            AudioHardwareDestroyProcessTap(tapID)
            tapID = AudioObjectID(kAudioObjectUnknown)
        }
    }

    // MARK: - CoreAudio helpers

    private func audioObjectIDs(forPIDs pids: [pid_t]) -> [AudioObjectID] {
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyProcessObjectList,
            mScope:    kAudioObjectPropertyScopeGlobal,
            mElement:  kAudioObjectPropertyElementMain)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(
                AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size) == noErr,
              size > 0 else { return [] }

        var objs = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(
                AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size, &objs) == noErr
        else { return [] }

        return objs.filter { objID in
            var pid: pid_t = 0
            var pidAddr = AudioObjectPropertyAddress(
                mSelector: kAudioProcessPropertyPID,
                mScope:    kAudioObjectPropertyScopeGlobal,
                mElement:  kAudioObjectPropertyElementMain)
            var pidSize = UInt32(MemoryLayout<pid_t>.size)
            return AudioObjectGetPropertyData(objID, &pidAddr, 0, nil, &pidSize, &pid) == noErr
                && pids.contains(pid)
        }
    }

    private func stringProperty(_ selector: AudioObjectPropertySelector,
                                 object: AudioObjectID) -> String? {
        var addr = AudioObjectPropertyAddress(
            mSelector: selector,
            mScope:    kAudioObjectPropertyScopeGlobal,
            mElement:  kAudioObjectPropertyElementMain)
        var cfStr: CFString = "" as CFString
        var size = UInt32(MemoryLayout<CFString>.size)
        guard AudioObjectGetPropertyData(object, &addr, 0, nil, &size, &cfStr) == noErr else {
            return nil
        }
        return cfStr as String
    }

    private func defaultInputDeviceUID() -> String? {
        var deviceID = AudioDeviceID(0)
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultInputDevice,
            mScope:    kAudioObjectPropertyScopeGlobal,
            mElement:  kAudioObjectPropertyElementMain)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        guard AudioObjectGetPropertyData(
                AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size, &deviceID) == noErr
        else { return nil }
        return stringProperty(kAudioDevicePropertyDeviceUID, object: deviceID)
    }
}

// MARK: - Errors

public enum MeetingCaptureError: Error, LocalizedError {
    case tapCreationFailed(OSStatus)
    case tapUIDUnavailable
    case aggregateDeviceFailed(OSStatus)

    public var errorDescription: String? {
        switch self {
        case .tapCreationFailed(let s):     return "Process tap creation failed (\(s))"
        case .tapUIDUnavailable:            return "Could not read tap UID"
        case .aggregateDeviceFailed(let s): return "Aggregate device creation failed (\(s))"
        }
    }
}

// MARK: - DeviceAwareAudioProcessor
// Wraps WhisperKit's AudioProcessor, intercepting startRecordingLive to always use
// the injected AudioDeviceID (the private aggregate device). Everything else delegates
// to the real AudioProcessor so AudioStreamTranscriber works without modification.

final class DeviceAwareAudioProcessor: AudioProcessing {
    private let underlying = AudioProcessor()
    let deviceID: AudioDeviceID

    init(deviceID: AudioDeviceID) {
        self.deviceID = deviceID
    }

    // MARK: Recording (intercepted to inject device ID)

    func startRecordingLive(inputDeviceID: DeviceID? = nil,
                             callback: (([Float]) -> Void)?) throws {
        try underlying.startRecordingLive(inputDeviceID: deviceID, callback: callback)
    }

    func startStreamingRecordingLive(inputDeviceID: DeviceID? = nil)
        -> (AsyncThrowingStream<[Float], Error>, AsyncThrowingStream<[Float], Error>.Continuation) {
        underlying.startStreamingRecordingLive(inputDeviceID: deviceID)
    }

    func resumeRecordingLive(inputDeviceID: DeviceID? = nil,
                              callback: (([Float]) -> Void)?) throws {
        try underlying.resumeRecordingLive(inputDeviceID: deviceID, callback: callback)
    }

    // MARK: Delegated to underlying AudioProcessor

    var audioSamples: ContiguousArray<Float>    { underlying.audioSamples }
    var relativeEnergy: [Float]                 { underlying.relativeEnergy }
    var relativeEnergyWindow: Int {
        get { underlying.relativeEnergyWindow }
        set { underlying.relativeEnergyWindow = newValue }
    }

    func purgeAudioSamples(keepingLast keep: Int) { underlying.purgeAudioSamples(keepingLast: keep) }
    func pauseRecording()                          { underlying.pauseRecording() }
    func stopRecording()                           { underlying.stopRecording() }

    func padOrTrim(fromArray audioArray: [Float], startAt startIndex: Int,
                   toLength frameLength: Int) -> (any AudioProcessorOutputType)? {
        underlying.padOrTrim(fromArray: audioArray, startAt: startIndex, toLength: frameLength)
    }

    // MARK: Static (forwarded to AudioProcessor)

    static func loadAudio(fromPath audioFilePath: String,
                           channelMode: ChannelMode,
                           startTime: Double?,
                           endTime: Double?,
                           maxReadFrameSize: AVAudioFrameCount?) throws -> AVAudioPCMBuffer {
        try AudioProcessor.loadAudio(fromPath: audioFilePath, channelMode: channelMode,
                                      startTime: startTime, endTime: endTime,
                                      maxReadFrameSize: maxReadFrameSize)
    }

    static func loadAudio(at audioPaths: [String],
                           channelMode: ChannelMode) async -> [Result<[Float], Swift.Error>] {
        await AudioProcessor.loadAudio(at: audioPaths, channelMode: channelMode)
    }

    static func padOrTrimAudio(fromArray audioArray: [Float],
                                startAt startIndex: Int,
                                toLength frameLength: Int,
                                saveSegment: Bool) -> MLMultiArray? {
        AudioProcessor.padOrTrimAudio(fromArray: audioArray, startAt: startIndex,
                                       toLength: frameLength, saveSegment: saveSegment)
    }
}
