import CoreAudio

/// Volume of the headset's own Core Audio device, so the slider controls the WH-1000XM4 even when
/// the system output is another device or an aggregate device that contains it.
enum VolumeController {
    /// 0...100, or nil when the headset isn't available as an audio device.
    static func currentVolume() -> Int? {
        guard let device = headsetDevice() else { return nil }
        let levels = volumeElements(of: device).compactMap { element -> Float32? in
            var scalar: Float32 = 0
            var size = UInt32(MemoryLayout<Float32>.size)
            var address = outputAddress(kAudioDevicePropertyVolumeScalar, element: element)
            return AudioObjectGetPropertyData(device, &address, 0, nil, &size, &scalar) == noErr ? scalar : nil
        }
        return levels.max().map { Int(($0 * 100).rounded()) }
    }

    static func setVolume(_ value: Int) {
        guard let device = headsetDevice() else {
            Log.debug("Headset audio device not found; volume unchanged")
            return
        }
        var scalar = Float32(min(100, max(0, value))) / 100
        for element in volumeElements(of: device) {
            var address = outputAddress(kAudioDevicePropertyVolumeScalar, element: element)
            let status = AudioObjectSetPropertyData(device, &address, 0, nil, UInt32(MemoryLayout<Float32>.size), &scalar)
            if status != noErr {
                Log.error("Setting headset volume failed (\(status))")
            }
        }
    }

    /// The main element if it has a settable volume, otherwise the individual stereo channels.
    private static func volumeElements(of device: AudioObjectID) -> [AudioObjectPropertyElement] {
        let settable = [kAudioObjectPropertyElementMain, 1, 2].filter { element in
            var address = outputAddress(kAudioDevicePropertyVolumeScalar, element: element)
            var isSettable: DarwinBoolean = false
            return AudioObjectHasProperty(device, &address)
                && AudioObjectIsPropertySettable(device, &address, &isSettable) == noErr
                && isSettable.boolValue
        }
        return settable.contains(kAudioObjectPropertyElementMain) ? [kAudioObjectPropertyElementMain] : settable
    }

    /// The Bluetooth output device named like the headset; aggregates are skipped by transport type.
    private static func headsetDevice() -> AudioObjectID? {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDevices,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size) == noErr else { return nil }
        var devices = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &devices) == noErr else { return nil }

        return devices.first { device in
            let transport = transportType(of: device)
            return (transport == kAudioDeviceTransportTypeBluetooth || transport == kAudioDeviceTransportTypeBluetoothLE)
                && hasOutputStreams(device)
                && (name(of: device)?.localizedCaseInsensitiveContains("WH-1000XM4") ?? false)
        }
    }

    private static func name(of device: AudioObjectID) -> String? {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioObjectPropertyName,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var name: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(device, &address, 0, nil, &size, &name) == noErr, let name else { return nil }
        return name.takeRetainedValue() as String
    }

    private static func transportType(of device: AudioObjectID) -> UInt32 {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyTransportType,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var transport: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        AudioObjectGetPropertyData(device, &address, 0, nil, &size, &transport)
        return transport
    }

    private static func hasOutputStreams(_ device: AudioObjectID) -> Bool {
        var address = outputAddress(kAudioDevicePropertyStreams)
        var size: UInt32 = 0
        return AudioObjectGetPropertyDataSize(device, &address, 0, nil, &size) == noErr && size > 0
    }

    private static func outputAddress(
        _ selector: AudioObjectPropertySelector,
        element: AudioObjectPropertyElement = kAudioObjectPropertyElementMain
    ) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioDevicePropertyScopeOutput, mElement: element)
    }
}
