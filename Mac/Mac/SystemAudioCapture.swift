import AVFoundation
import CoreAudio

/// Captures everything the Mac plays through a Core Audio process tap, as 48 kHz stereo Int16.
/// While it runs the Mac's own output can be silenced; stopping restores it.
final class SystemAudioCapture: @unchecked Sendable {
    struct Failure: LocalizedError {
        let step: LocalizedStringResource, code: OSStatus
        var errorDescription: String? { String(localized: "\(String(localized: step)) failed (\(code))") }
    }

    private let queue = DispatchQueue(label: "btmix.capture", qos: .userInteractive)
    private let output: @Sendable (Data, Float) -> Void
    private var tap = AudioObjectID(kAudioObjectUnknown)
    private var device = AudioObjectID(kAudioObjectUnknown)
    private var proc: AudioDeviceIOProcID?
    private var watched = AudioObjectID(kAudioObjectUnknown)
    private var rateListener: AudioObjectPropertyListenerBlock?

    /// Called on the main queue when the output device's sample rate changes; capture must be restarted.
    var onFormatChange: (@Sendable () -> Void)?

    /// `output` receives PCM and its peak on a private queue.
    init(output: @escaping @Sendable (Data, Float) -> Void) { self.output = output }
    deinit { stop() }

    func start(muteLocal: Bool) throws {
        stop()
        do {
            let d = CATapDescription(stereoGlobalTapButExcludeProcesses: [])
            d.name = "SoundBridge"
            d.isPrivate = true
            d.muteBehavior = muteLocal ? .mutedWhenTapped : .unmuted
            try check(AudioHardwareCreateProcessTap(d, &tap), "Create system audio tap")

            var format = AudioStreamBasicDescription()
            var size = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
            var a = Self.address(kAudioTapPropertyFormat)
            try check(AudioObjectGetPropertyData(tap, &a, 0, nil, &size, &format), "Read capture format")

            let (outputID, uid) = try Self.defaultOutput()
            let config: [String: Any] = [
                kAudioAggregateDeviceNameKey: "SoundBridge",
                kAudioAggregateDeviceUIDKey: UUID().uuidString,
                kAudioAggregateDeviceMainSubDeviceKey: uid,
                kAudioAggregateDeviceIsPrivateKey: true,
                kAudioAggregateDeviceTapAutoStartKey: true,
                kAudioAggregateDeviceSubDeviceListKey: [[kAudioSubDeviceUIDKey: uid]],
                kAudioAggregateDeviceTapListKey: [[kAudioSubTapUIDKey: d.uuid.uuidString,
                                                   kAudioSubTapDriftCompensationKey: true]],
            ]
            try check(AudioHardwareCreateAggregateDevice(config as CFDictionary, &device), "Create capture device")
            var frames: UInt32 = 240
            a = Self.address(kAudioDevicePropertyBufferFrameSize)
            AudioObjectSetPropertyData(device, &a, 0, nil, 4, &frames)  // a preference; ignore refusal

            // The tap reports 48 kHz, but the aggregate delivers it at the output device's rate
            // (e.g. 96 kHz on recent MacBook speakers). Labelling it 48 kHz sends audio twice too fast.
            var rate = 0.0
            size = UInt32(MemoryLayout<Double>.size)
            a = Self.address(kAudioDevicePropertyNominalSampleRate)
            try check(AudioObjectGetPropertyData(device, &a, 0, nil, &size, &rate), "Read sample rate")
            if rate > 0 { format.mSampleRate = rate }
            let handler = onFormatChange
            let listener: AudioObjectPropertyListenerBlock = { _, _ in handler?() }
            try check(AudioObjectAddPropertyListenerBlock(outputID, &a, .main, listener), "Watch sample rate")
            watched = outputID
            rateListener = listener

            guard let input = AVAudioFormat(streamDescription: &format),
                  let target = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 48000, channels: 2, interleaved: true),
                  let converter = AVAudioConverter(from: input, to: target) else { throw Failure(step: "Convert audio format", code: -1) }
            let output = self.output
            try check(AudioDeviceCreateIOProcIDWithBlock(&proc, device, queue) { _, data, _, _, _ in
                guard let source = AVAudioPCMBuffer(pcmFormat: input, bufferListNoCopy: data), source.frameLength > 0,
                      let converted = AVAudioPCMBuffer(pcmFormat: target, frameCapacity:
                        AVAudioFrameCount(Double(source.frameLength) * 48000 / input.sampleRate) + 32) else { return }
                var used = false
                converter.convert(to: converted, error: nil) { _, status in
                    status.pointee = used ? .noDataNow : .haveData
                    defer { used = true }
                    return used ? nil : source
                }
                guard converted.frameLength > 0 else { return }
                let n = Int(converted.frameLength) * 2
                let samples = UnsafeBufferPointer(start: converted.int16ChannelData![0], count: n)
                let peak = samples.reduce(0) { max($0, abs(Int32($1))) }
                output(Data(buffer: samples), Float(peak) / 32768)
            }, "Create capture callback")
            try check(AudioDeviceStart(device, proc), "Start capture")
        } catch {
            stop()
            throw error
        }
    }

    func stop() {
        if let rateListener {
            var a = Self.address(kAudioDevicePropertyNominalSampleRate)
            AudioObjectRemovePropertyListenerBlock(watched, &a, .main, rateListener)
        }
        rateListener = nil
        watched = AudioObjectID(kAudioObjectUnknown)
        if let proc {
            AudioDeviceStop(device, proc)
            AudioDeviceDestroyIOProcID(device, proc)
        }
        proc = nil
        if device != kAudioObjectUnknown { AudioHardwareDestroyAggregateDevice(device) }
        if tap != kAudioObjectUnknown { AudioHardwareDestroyProcessTap(tap) }
        device = AudioObjectID(kAudioObjectUnknown)
        tap = AudioObjectID(kAudioObjectUnknown)
    }

    static func onDefaultOutputChange(_ handler: @escaping @Sendable () -> Void) {
        var a = address(kAudioHardwarePropertyDefaultOutputDevice)
        AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &a, .main) { _, _ in handler() }
    }

    private static func defaultOutput() throws -> (AudioObjectID, String) {
        var id = AudioObjectID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        var a = address(kAudioHardwarePropertyDefaultOutputDevice)
        var err = AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &a, 0, nil, &size, &id)
        guard err == noErr, id != kAudioObjectUnknown else { throw Failure(step: "Find output device", code: err) }
        var uid: Unmanaged<CFString>?
        size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        a = address(kAudioDevicePropertyDeviceUID)
        err = AudioObjectGetPropertyData(id, &a, 0, nil, &size, &uid)
        guard err == noErr, let uid else { throw Failure(step: "Read output device", code: err) }
        return (id, uid.takeRetainedValue() as String)
    }

    private static func address(_ s: AudioObjectPropertySelector) -> AudioObjectPropertyAddress {
        .init(mSelector: s, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
    }

    private func check(_ code: OSStatus, _ step: LocalizedStringResource) throws {
        if code != noErr { throw Failure(step: step, code: code) }
    }
}
