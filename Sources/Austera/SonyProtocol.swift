// Command layouts for the Sony "MDR" protocol (v1, used by WH-1000XM4) are ported from
// Gadgetbridge's SonyProtocolImplV1 (AGPL-3.0), https://codeberg.org/Freeyourgadget/Gadgetbridge
import Foundation

enum SonyMode: Equatable {
    case noiseCancelling
    case windNoiseReduction
    case ambient(level: Int, focusOnVoice: Bool)
    case off

    var title: String {
        switch self {
        case .noiseCancelling:
            return "Noise Cancelling"
        case .windNoiseReduction:
            return "Wind Noise Reduction"
        case .ambient:
            return "Ambient Sound"
        case .off:
            return "Sound Control Off"
        }
    }

    var isAmbient: Bool {
        if case .ambient = self { return true }
        return false
    }

    /// Noise cancelling and wind noise reduction share the "Noise" segment.
    var isNoiseCancelling: Bool {
        self == .noiseCancelling || self == .windNoiseReduction
    }
}

struct BatteryReport: Equatable {
    let percentage: Int
    let isCharging: Bool
}

struct SpeakToChatConfig: Equatable {
    enum Sensitivity: UInt8, CaseIterable {
        case auto = 0, high = 1, low = 2
        var title: String { ["Auto", "High", "Low"][Int(rawValue)] }
    }

    enum Timeout: UInt8, CaseIterable {
        case short = 0, standard = 1, long = 2, off = 3
        var title: String { ["Short (5s)", "Standard (15s)", "Long (30s)", "Don't End Automatically"][Int(rawValue)] }
    }

    var sensitivity: Sensitivity
    var focusOnVoice: Bool
    var timeout: Timeout
}

struct Equalizer: Equatable {
    static let presets: [(code: UInt8, title: String)] = [
        (0x00, "Off"), (0x10, "Bright"), (0x11, "Excited"), (0x12, "Mellow"), (0x13, "Relaxed"),
        (0x14, "Vocal"), (0x15, "Treble Boost"), (0x16, "Bass Boost"), (0x17, "Speech"),
        (0xa0, "Manual"), (0xa1, "Custom 1"), (0xa2, "Custom 2")
    ]

    var preset: UInt8
    /// Clear Bass followed by the five bands, each -10...10.
    var bands: [Int]
}

enum OptimizerStatus: UInt8 {
    case notRunning = 0x00
    case wearingCondition = 0x01
    case atmosphericPressure = 0x02
    case analyzing = 0x10
    case finished = 0x11

    var isRunning: Bool { self != .notRunning && self != .finished }
}

/// Everything the headset reports besides the sound mode; nil means "not reported yet".
struct HeadsetSettings: Equatable {
    var battery: BatteryReport?
    var speakToChat: Bool?
    var speakToChatConfig: SpeakToChatConfig?
    var equalizer: Equalizer?
    var dsee: Bool?
    var touchPanel: Bool?
    var pauseWhenTakenOff: Bool?
    var powerOffWhenTakenOff: Bool?
    var voiceNotifications: Bool?
    var optimizer: OptimizerStatus?
}

/// On/off settings, in menu order.
enum HeadsetToggle: CaseIterable {
    case dsee, touchPanel, pauseWhenTakenOff, powerOffWhenTakenOff, voiceNotifications

    var title: String {
        switch self {
        case .dsee: return "DSEE Extreme"
        case .touchPanel: return "Touch Sensor Controls"
        case .pauseWhenTakenOff: return "Pause When Taken Off"
        case .powerOffWhenTakenOff: return "Power Off When Taken Off"
        case .voiceNotifications: return "Voice Guidance"
        }
    }

    var keyPath: WritableKeyPath<HeadsetSettings, Bool?> {
        switch self {
        case .dsee: return \.dsee
        case .touchPanel: return \.touchPanel
        case .pauseWhenTakenOff: return \.pauseWhenTakenOff
        case .powerOffWhenTakenOff: return \.powerOffWhenTakenOff
        case .voiceNotifications: return \.voiceNotifications
        }
    }

    func request(_ enabled: Bool) -> SonyRequest {
        switch self {
        case .dsee: return SonyProtocol.setDSEE(enabled)
        case .touchPanel: return SonyProtocol.setTouchPanel(enabled)
        case .pauseWhenTakenOff: return SonyProtocol.setPauseWhenTakenOff(enabled)
        case .powerOffWhenTakenOff: return SonyProtocol.setPowerOffWhenTakenOff(enabled)
        case .voiceNotifications: return SonyProtocol.setVoiceNotifications(enabled)
        }
    }
}

struct SonyRequest: Equatable {
    let dataType: UInt8
    let payload: [UInt8]

    /// Requests with the same key overwrite each other in the send queue (e.g. slider drags).
    var key: [UInt8] { [dataType] + payload.prefix(2) }
}

struct SonyFrame: Equatable {
    let dataType: UInt8
    let sequence: UInt8
    let payload: Data
}

enum SonyProtocol {
    static let ack: UInt8 = 0x01
    static let command1: UInt8 = 0x0c
    static let command2: UInt8 = 0x0e

    private static let startMarker: UInt8 = 0x3e
    private static let endMarker: UInt8 = 0x3c
    private static let escapeMarker: UInt8 = 0x3d

    // MARK: Requests

    static let initialize = SonyRequest(dataType: command1, payload: [0x00, 0x00])

    /// Everything the WH-1000XM4 can report, asked for once after connecting.
    static let initialQueries: [SonyRequest] = [
        getBattery,
        SonyRequest(dataType: command1, payload: [0x66, 0x02]),  // sound mode
        SonyRequest(dataType: command1, payload: [0xf6, 0x05]),  // speak-to-chat on/off
        SonyRequest(dataType: command1, payload: [0xfa, 0x05]),  // speak-to-chat config
        getEqualizer,
        SonyRequest(dataType: command1, payload: [0xe6, 0x02]),  // DSEE Extreme
        SonyRequest(dataType: command1, payload: [0xd6, 0xd1]),  // touch panel
        SonyRequest(dataType: command1, payload: [0xf6, 0x03]),  // pause when taken off
        SonyRequest(dataType: command1, payload: [0xf6, 0x04]),  // automatic power off
        SonyRequest(dataType: command2, payload: [0x46, 0x01, 0x01])  // voice notifications
    ]

    static let getBattery = SonyRequest(dataType: command1, payload: [0x10, 0x00])
    static let getEqualizer = SonyRequest(dataType: command1, payload: [0x56, 0x01])

    static func setMode(_ mode: SonyMode, ambientLevel: Int, focusOnVoice: Bool) -> SonyRequest {
        let noiseMode: UInt8
        switch mode {
        case .noiseCancelling: noiseMode = 2
        case .windNoiseReduction: noiseMode = 1
        case .ambient, .off: noiseMode = 0
        }
        let level: UInt8 = mode.isNoiseCancelling ? 0 : UInt8(max(1, min(20, ambientLevel)))
        return SonyRequest(dataType: command1, payload: [
            0x68, 0x02,
            mode == .off ? 0x00 : 0x11,
            0x02,  // device supports wind noise reduction
            noiseMode,
            0x01,
            focusOnVoice ? 0x01 : 0x00,
            level
        ])
    }

    static func setSpeakToChat(_ enabled: Bool) -> SonyRequest {
        SonyRequest(dataType: command1, payload: [0xf8, 0x05, 0x01, byte(enabled)])
    }

    static func setSpeakToChatConfig(_ config: SpeakToChatConfig) -> SonyRequest {
        SonyRequest(dataType: command1, payload: [
            0xfc, 0x05, 0x00, config.sensitivity.rawValue, byte(config.focusOnVoice), config.timeout.rawValue
        ])
    }

    static func setEqualizerPreset(_ preset: UInt8) -> SonyRequest {
        SonyRequest(dataType: command1, payload: [0x58, 0x01, preset, 0x00])
    }

    /// Preset byte ff: the headset writes the bands into the selected preset (verified: on Custom 1
    /// it stays A1 with the new values; Sony's app sends the same while on Manual).
    static func setEqualizerBands(_ bands: [Int]) -> SonyRequest {
        SonyRequest(dataType: command1, payload: [0x58, 0x01, 0xff, 0x06] + bands.map { UInt8(max(-10, min(10, $0)) + 10) })
    }

    static func setDSEE(_ enabled: Bool) -> SonyRequest {
        SonyRequest(dataType: command1, payload: [0xe8, 0x02, 0x00, byte(enabled)])
    }

    /// Sub-ID d1 is TOUCH_PANEL_SETTING on the WH-1000XM4 (fw 3.0.1). Gadgetbridge uses d2 for the
    /// touch sensor, but there d2 is MULTIPOINT_SETTING (per the headset's d0/d1 capability reply).
    static func setTouchPanel(_ enabled: Bool) -> SonyRequest {
        SonyRequest(dataType: command1, payload: [0xd8, 0xd1, 0x01, byte(enabled)])
    }

    static func setPauseWhenTakenOff(_ enabled: Bool) -> SonyRequest {
        SonyRequest(dataType: command1, payload: [0xf8, 0x03, 0x00, byte(enabled)])
    }

    static func setPowerOffWhenTakenOff(_ enabled: Bool) -> SonyRequest {
        SonyRequest(dataType: command1, payload: [0xf8, 0x04, 0x01, enabled ? 0x10 : 0x11, 0x00])
    }

    static func setVoiceNotifications(_ enabled: Bool) -> SonyRequest {
        SonyRequest(dataType: command2, payload: [0x48, 0x01, 0x01, byte(enabled)])
    }

    static func runOptimizer(_ start: Bool) -> SonyRequest {
        SonyRequest(dataType: command1, payload: [0x84, 0x01, 0x00, byte(start)])
    }

    // MARK: Replies and notifications

    /// Applies a reply/notification to `settings`; returns the sound mode if the frame reports one.
    static func decode(_ frame: SonyFrame, into settings: inout HeadsetSettings) -> SonyMode? {
        let p = [UInt8](frame.payload)
        guard let code = p.first else { return nil }
        // Replies are get+1, notifications get+3.
        func reply(to get: UInt8) -> Bool { code == get &+ 1 || code == get &+ 3 }
        func bool(_ index: Int) -> Bool? {
            guard index < p.count, p[index] <= 1 else { return nil }
            return p[index] == 1
        }

        if frame.dataType == command2 {
            if reply(to: 0x46), p.count == 4 { settings.voiceNotifications = bool(3) ?? settings.voiceNotifications }
            return nil
        }
        guard frame.dataType == command1 else { return nil }

        switch code {
        case _ where reply(to: 0x10) && p.count >= 4 && p[1] == 0x00:
            settings.battery = BatteryReport(percentage: Int(min(p[2], 100)), isCharging: p[3] == 1)
        case _ where reply(to: 0x66) && p.count == 8 && p[1] == 0x02:
            return mode(from: p)
        case _ where reply(to: 0x56) && p.count == 10:
            settings.equalizer = Equalizer(preset: p[2], bands: p[4..<10].map { Int($0) - 10 })
        case _ where reply(to: 0xe6) && p.count == 4 && p[1] == 0x02:
            settings.dsee = bool(3) ?? settings.dsee
        case _ where reply(to: 0xd6) && p.count == 4 && p[1] == 0xd1 && p[2] == 0x01:
            settings.touchPanel = bool(3) ?? settings.touchPanel
        case _ where reply(to: 0xf6) && p.count >= 4:
            switch p[1] {
            case 0x03:
                settings.pauseWhenTakenOff = bool(3) ?? settings.pauseWhenTakenOff
            case 0x04 where p.count == 5 && p[4] == 0x00 && (p[3] == 0x10 || p[3] == 0x11):
                settings.powerOffWhenTakenOff = p[3] == 0x10
            // Byte 2: the query reply has 00, notifications after a change 01; a following
            // "f9 05 02 xx" notification is a different status and must not overwrite the setting.
            case 0x05 where p[2] <= 0x01:
                settings.speakToChat = bool(3) ?? settings.speakToChat
            default:
                break
            }
        case _ where reply(to: 0xfa) && p.count == 6 && p[1] == 0x05:
            if let sensitivity = SpeakToChatConfig.Sensitivity(rawValue: p[3]),
               let focusOnVoice = bool(4),
               let timeout = SpeakToChatConfig.Timeout(rawValue: p[5]) {
                settings.speakToChatConfig = SpeakToChatConfig(sensitivity: sensitivity, focusOnVoice: focusOnVoice, timeout: timeout)
            }
        case 0x85 where p.count == 4:
            settings.optimizer = OptimizerStatus(rawValue: p[3]) ?? settings.optimizer
        default:
            break
        }
        return nil
    }

    private static func mode(from p: [UInt8]) -> SonyMode? {
        if p[2] == 0x00 { return .off }
        guard p[2] == 0x01 || p[2] == 0x11, p[6] <= 1 else { return nil }
        let ambient = SonyMode.ambient(level: max(1, min(20, Int(p[7]))), focusOnVoice: p[6] == 1)

        switch (p[3], p[4]) {
        case (_, 0x00): return ambient
        case (0x02, 0x01): return .windNoiseReduction
        case (0x02, 0x02), (0x00, 0x01): return .noiseCancelling
        default: return nil
        }
    }

    // MARK: Framing

    static func encode(_ request: SonyRequest, sequence: UInt8) -> Data {
        package(payload: request.payload, dataType: request.dataType, sequence: sequence)
    }

    static func acknowledgement(for frame: SonyFrame) -> Data {
        package(payload: [], dataType: ack, sequence: frame.sequence ^ 1)
    }

    static func parseFrame(_ data: Data) -> SonyFrame? {
        let bytes = [UInt8](data)
        guard bytes.count >= 2, bytes.first == startMarker, bytes.last == endMarker else { return nil }
        let inner = unescape(Array(bytes.dropFirst().dropLast()))
        guard inner.count >= 7, inner.last == checksum(Array(inner.dropLast())) else { return nil }

        let dataSize = (Int(inner[2]) << 24) | (Int(inner[3]) << 16) | (Int(inner[4]) << 8) | Int(inner[5])
        guard dataSize == inner.count - 7 else { return nil }
        return SonyFrame(dataType: inner[0], sequence: inner[1], payload: Data(inner[6..<(6 + dataSize)]))
    }

    private static func package(payload: [UInt8], dataType: UInt8, sequence: UInt8) -> Data {
        let size = payload.count
        var inner: [UInt8] = [dataType, sequence, UInt8(size >> 24 & 0xff), UInt8(size >> 16 & 0xff), UInt8(size >> 8 & 0xff), UInt8(size & 0xff)]
        inner += payload
        inner.append(checksum(inner))
        return Data([startMarker] + escape(inner) + [endMarker])
    }

    private static func checksum(_ bytes: [UInt8]) -> UInt8 {
        bytes.reduce(0, &+)
    }

    // 0x3c/0x3d/0x3e are sent as 0x3d followed by the byte with bit 4 cleared.
    private static func escape(_ bytes: [UInt8]) -> [UInt8] {
        bytes.flatMap { (endMarker...startMarker).contains($0) ? [escapeMarker, $0 & 0xef] : [$0] }
    }

    private static func unescape(_ bytes: [UInt8]) -> [UInt8] {
        var result: [UInt8] = []
        var escaped = false
        for byte in bytes {
            if escaped {
                result.append(byte | 0x10)
                escaped = false
            } else if byte == escapeMarker {
                escaped = true
            } else {
                result.append(byte)
            }
        }
        return result
    }

    private static func byte(_ value: Bool) -> UInt8 { value ? 0x01 : 0x00 }
}

extension Data {
    var xm4Hex: String {
        map { String(format: "%02X", $0) }.joined(separator: " ")
    }
}
