// Expected bytes come from Gadgetbridge's SonyProtocolImplV1Test (AGPL-3.0).
import Foundation
import Testing
@testable import Austera

private func hex(_ request: SonyRequest) -> String {
    request.payload.map { String(format: "%02x", $0) }.joined(separator: ":")
}

private func frame(_ hex: String, type: UInt8 = SonyProtocol.command1) -> SonyFrame {
    SonyFrame(dataType: type, sequence: 0, payload: Data(hex.split(separator: ":").map { UInt8($0, radix: 16)! }))
}

@Test func encodesSoundModes() {
    #expect(hex(SonyProtocol.setMode(.noiseCancelling, ambientLevel: 15, focusOnVoice: false)) == "68:02:11:02:02:01:00:00")
    #expect(hex(SonyProtocol.setMode(.windNoiseReduction, ambientLevel: 15, focusOnVoice: true)) == "68:02:11:02:01:01:01:00")
    #expect(hex(SonyProtocol.setMode(.ambient(level: 10, focusOnVoice: true), ambientLevel: 10, focusOnVoice: true)) == "68:02:11:02:00:01:01:0a")
    // Level 1 used to be sent as wind noise reduction.
    #expect(hex(SonyProtocol.setMode(.ambient(level: 1, focusOnVoice: false), ambientLevel: 1, focusOnVoice: false)) == "68:02:11:02:00:01:00:01")
    #expect(hex(SonyProtocol.setMode(.off, ambientLevel: 5, focusOnVoice: true)) == "68:02:00:02:00:01:01:05")
}

@Test func encodesSettings() {
    #expect(hex(SonyProtocol.setSpeakToChat(true)) == "f8:05:01:01")
    #expect(hex(SonyProtocol.setSpeakToChatConfig(.init(sensitivity: .low, focusOnVoice: true, timeout: .long))) == "fc:05:00:02:01:02")
    #expect(hex(SonyProtocol.setEqualizerPreset(0x16)) == "58:01:16:00")
    #expect(hex(SonyProtocol.setEqualizerBands([-2, 10, 0, 3, 0, 5])) == "58:01:ff:06:08:14:0a:0d:0a:0f")
    #expect(hex(SonyProtocol.setDSEE(true)) == "e8:02:00:01")
    #expect(hex(SonyProtocol.setTouchSensor(false)) == "d8:d2:01:00")
    #expect(hex(SonyProtocol.setPauseWhenTakenOff(true)) == "f8:03:00:01")
    #expect(hex(SonyProtocol.setPowerOffWhenTakenOff(true)) == "f8:04:01:10:00")
    #expect(hex(SonyProtocol.setPowerOffWhenTakenOff(false)) == "f8:04:01:11:00")
    let voice = SonyProtocol.setVoiceNotifications(false)
    #expect(voice.dataType == SonyProtocol.command2 && hex(voice) == "48:01:01:00")
}

@Test func decodesSoundModes() {
    var settings = HeadsetSettings()
    #expect(SonyProtocol.decode(frame("69:02:01:02:02:01:00:00"), into: &settings) == .noiseCancelling)
    #expect(SonyProtocol.decode(frame("67:02:01:02:01:01:00:00"), into: &settings) == .windNoiseReduction)
    #expect(SonyProtocol.decode(frame("69:02:01:02:00:01:01:0f"), into: &settings) == .ambient(level: 15, focusOnVoice: true))
    #expect(SonyProtocol.decode(frame("69:02:00:02:00:01:00:0a"), into: &settings) == .off)
    #expect(settings == HeadsetSettings())
}

@Test func decodesSettings() {
    var settings = HeadsetSettings()
    for payload in ["13:00:46:01", "f9:05:01:01", "fb:05:00:01:00:02", "57:01:a0:06:08:14:0a:0d:0a:0f",
                    "e9:02:00:01", "d7:d2:01:00", "f7:03:00:01", "f9:04:01:10:00", "85:01:00:10"] {
        #expect(SonyProtocol.decode(frame(payload), into: &settings) == nil)
    }
    _ = SonyProtocol.decode(frame("47:01:01:01", type: SonyProtocol.command2), into: &settings)

    #expect(settings == HeadsetSettings(
        battery: BatteryReport(percentage: 70, isCharging: true),
        speakToChat: true,
        speakToChatConfig: SpeakToChatConfig(sensitivity: .high, focusOnVoice: false, timeout: .long),
        equalizer: Equalizer(preset: 0xa0, bands: [-2, 10, 0, 3, 0, 5]),
        dsee: true,
        touchSensor: false,
        pauseWhenTakenOff: true,
        powerOffWhenTakenOff: true,
        voiceNotifications: true,
        optimizer: .analyzing
    ))
}

@Test func framesRoundTripWithEscaping() throws {
    // 0x3c/0x3d/0x3e in the body must be escaped so they can't end the frame early.
    let request = SonyRequest(dataType: SonyProtocol.command1, payload: [0x3c, 0x3d, 0x3e, 0x00])
    let encoded = SonyProtocol.encode(request, sequence: 1)
    #expect(encoded.dropFirst().dropLast().allSatisfy { $0 != 0x3c && $0 != 0x3e })

    let parsed = try #require(SonyProtocol.parseFrame(encoded))
    #expect(parsed == SonyFrame(dataType: SonyProtocol.command1, sequence: 1, payload: Data(request.payload)))

    let ack = try #require(SonyProtocol.parseFrame(SonyProtocol.acknowledgement(for: parsed)))
    #expect(ack.dataType == SonyProtocol.ack && ack.sequence == 0 && ack.payload.isEmpty)
}

@Test func rejectsCorruptFrames() {
    var bytes = [UInt8](SonyProtocol.encode(SonyProtocol.getBattery, sequence: 0))
    bytes[bytes.count - 2] &+= 1  // checksum
    #expect(SonyProtocol.parseFrame(Data(bytes)) == nil)
}
