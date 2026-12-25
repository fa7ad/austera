import Foundation
import IOBluetooth

enum ConnectionState: Equatable {
    case idle
    case connecting
    case connected
    case failed(String)
}

final class SonyBluetoothClient: NSObject {
    private static let serviceUUIDBytes: [UInt8] = [
        0x96, 0xcc, 0x20, 0x3e, 0x50, 0x68, 0x46, 0xad,
        0xb3, 0x2d, 0xe3, 0x16, 0xf5, 0xe0, 0x69, 0xba
    ]
    private static let ackTimeout: TimeInterval = 1
    private static let maxAttempts = 3

    // Owned by `queue`.
    private let queue = DispatchQueue(label: "com.fa7ad.Austera.bluetooth")
    private var channel: IOBluetoothRFCOMMChannel?
    private var connectedDevice: IOBluetoothDevice?
    private var sequence: UInt8 = 0
    private var incomingBuffer = Data()
    private var lastIncomingFrame: SonyFrame?
    /// The headset takes one command at a time: the next is sent once the previous is ACKed.
    private var outbox: [SonyRequest] = []
    private var inFlight: SonyRequest?
    private var inFlightAttempts = 0
    private var ackTimer: DispatchWorkItem?
    private var batteryRefreshTimer: DispatchSourceTimer?

    // Owned by the main thread.
    private var pendingMode: SonyMode?
    private var pendingModeExpiresAt: Date?
    private var lastAmbientLevel = 10
    private var lastFocusOnVoice = false

    var onStateChange: ((ConnectionState) -> Void)?
    var onModeChange: ((SonyMode) -> Void)?
    var onSettingsChange: ((HeadsetSettings) -> Void)?

    private(set) var connectionState: ConnectionState = .idle {
        didSet { onStateChange?(connectionState) }
    }

    private(set) var settings = HeadsetSettings() {
        didSet { onSettingsChange?(settings) }
    }

    private(set) var mode: SonyMode? {
        didSet {
            if let mode {
                onModeChange?(mode)
            } else {
                onStateChange?(connectionState)
            }
        }
    }

    var ambientLevel: Int {
        if case let .ambient(level, _) = mode { return level }
        return lastAmbientLevel
    }

    var focusOnVoice: Bool {
        if case let .ambient(_, focusOnVoice) = mode { return focusOnVoice }
        return lastFocusOnVoice
    }

    var isSwitchingMode: Bool {
        guard let pendingModeExpiresAt else { return false }
        return Date() < pendingModeExpiresAt
    }

    func start() {
        Log.info("Starting")
        logPairedDevices()

        if findPairedHeadset() != nil {
            connectionState = .idle
            connect()
        } else {
            connectionState = .failed("Pair WH-1000XM4 in System Settings first")
        }
    }

    func connect() {
        guard connectionState != .connecting else { return }
        Log.info("Connecting to WH-1000XM4")
        connectionState = .connecting

        queue.async { [weak self] in
            self?.prepareConnection()
        }
    }

    func disconnect() {
        Log.info("Disconnecting")
        queue.async { [weak self] in
            guard let self else { return }
            self.channel?.close()
            let device = self.connectedDevice ?? self.findPairedHeadset()
            let closeStatus = device?.closeConnection()
            Log.debug("closeConnection status=\(closeStatus.map(String.init) ?? "no device")")
            self.resetConnection()
        }
    }

    // MARK: Commands

    func setMode(_ mode: SonyMode) {
        Log.info("Switching to \(mode.title)")
        if case let .ambient(level, focusOnVoice) = mode {
            lastAmbientLevel = level
            lastFocusOnVoice = focusOnVoice
        }

        self.mode = mode
        pendingMode = mode
        pendingModeExpiresAt = Date().addingTimeInterval(0.7)
        send(SonyProtocol.setMode(mode, ambientLevel: lastAmbientLevel, focusOnVoice: lastFocusOnVoice))
    }

    func setAmbientLevel(_ level: Int) {
        setMode(.ambient(level: max(1, min(20, level)), focusOnVoice: focusOnVoice))
    }

    func setFocusOnVoice(_ enabled: Bool) {
        setMode(.ambient(level: ambientLevel, focusOnVoice: enabled))
    }

    func setWindNoiseReduction(_ enabled: Bool) {
        setMode(enabled ? .windNoiseReduction : .noiseCancelling)
    }

    func setToggle(_ toggle: HeadsetToggle, _ enabled: Bool) {
        settings[keyPath: toggle.keyPath] = enabled
        send(toggle.request(enabled))
    }

    func setSpeakToChat(_ enabled: Bool) {
        settings.speakToChat = enabled
        send(SonyProtocol.setSpeakToChat(enabled))
    }

    func setSpeakToChatConfig(_ config: SpeakToChatConfig) {
        settings.speakToChatConfig = config
        send(SonyProtocol.setSpeakToChatConfig(config))
    }

    func setEqualizerPreset(_ preset: UInt8) {
        settings.equalizer?.preset = preset
        send(SonyProtocol.setEqualizerPreset(preset))
    }

    /// `finished` is true when the slider is released: then the EQ is read back, as Sony's app does,
    /// since the headset decides which preset (Manual / Custom) the bands end up in.
    func setEqualizerBand(_ index: Int, to value: Int, finished: Bool) {
        guard var equalizer = settings.equalizer, equalizer.bands.indices.contains(index) else { return }
        equalizer.bands[index] = value
        settings.equalizer = equalizer
        let requests = [SonyProtocol.setEqualizerBands(equalizer.bands)] + (finished ? [SonyProtocol.getEqualizer] : [])
        queue.async { [weak self] in
            self?.enqueue(requests)
        }
    }

    func toggleOptimizer() {
        let start = !(settings.optimizer?.isRunning ?? false)
        settings.optimizer = start ? .wearingCondition : .notRunning
        send(SonyProtocol.runOptimizer(start))
    }

    // MARK: Connection

    private func prepareConnection() {
        guard let device = findPairedHeadset() else {
            Log.error("No paired WH-1000XM4 device found")
            DispatchQueue.main.async {
                self.connectionState = .failed("WH-1000XM4 is not paired")
            }
            return
        }

        let deviceName = device.nameOrAddress ?? device.name ?? "<unknown>"
        Log.debug("Selected device: \(deviceName), connected=\(device.isConnected())")

        if !device.isConnected() {
            let status = device.openConnection()
            Log.debug("openConnection status=\(status), connected=\(device.isConnected())")
        }

        let serviceUUID = Self.serviceUUIDBytes.withUnsafeBufferPointer { buffer -> IOBluetoothSDPUUID? in
            IOBluetoothSDPUUID(bytes: buffer.baseAddress, length: buffer.count)
        }

        guard let serviceUUID else {
            DispatchQueue.main.async {
                self.connectionState = .failed("Could not create Sony service UUID")
            }
            return
        }

        guard let service = findSonyService(on: device, uuid: serviceUUID) else {
            Log.error("Sony control service not found")
            DispatchQueue.main.async {
                self.connectionState = .failed("Sony control service not found")
            }
            return
        }

        var channelID = BluetoothRFCOMMChannelID()
        let channelIDStatus = service.getRFCOMMChannelID(&channelID)
        Log.debug("getRFCOMMChannelID status=\(channelIDStatus), channelID=\(channelID)")
        guard channelIDStatus == kIOReturnSuccess else {
            DispatchQueue.main.async {
                self.connectionState = .failed("RFCOMM channel not found (\(channelIDStatus))")
            }
            return
        }

        DispatchQueue.main.async {
            self.openChannel(device: device, channelID: channelID)
        }
    }

    private func openChannel(device: IOBluetoothDevice, channelID: BluetoothRFCOMMChannelID) {
        var openedChannel: IOBluetoothRFCOMMChannel?
        let openStatus = device.openRFCOMMChannelSync(&openedChannel, withChannelID: channelID, delegate: self)
        Log.debug("openRFCOMMChannelSync status=\(openStatus), channelOpen=\(openedChannel?.isOpen() ?? false)")
        guard openStatus == kIOReturnSuccess, let openedChannel else {
            connectionState = .failed("Open RFCOMM failed (\(openStatus))")
            return
        }

        connectionState = .connected
        Log.info("Connected on RFCOMM channel \(channelID)")

        queue.async { [weak self] in
            guard let self else { return }
            self.channel = openedChannel
            self.connectedDevice = device
            self.sequence = 0
            // Init handshake first; the queries follow, each after the previous one is ACKed.
            self.outbox = [SonyProtocol.initialize] + SonyProtocol.initialQueries
            self.sendNextRequest()
            self.startBatteryRefresh()
        }
    }

    /// Runs on `queue`.
    private func resetConnection() {
        channel = nil
        connectedDevice = nil
        incomingBuffer.removeAll()
        lastIncomingFrame = nil
        outbox.removeAll()
        inFlight = nil
        ackTimer?.cancel()
        ackTimer = nil
        batteryRefreshTimer?.cancel()
        batteryRefreshTimer = nil
        DispatchQueue.main.async {
            self.pendingMode = nil
            self.pendingModeExpiresAt = nil
            self.settings = HeadsetSettings()
            self.connectionState = .idle
        }
    }

    private func findPairedHeadset() -> IOBluetoothDevice? {
        let devices = IOBluetoothDevice.pairedDevices() as? [IOBluetoothDevice] ?? []
        let candidates = devices.filter { device in
            let name = device.nameOrAddress ?? device.name ?? ""
            return name.localizedCaseInsensitiveContains("WH-1000XM4")
        }

        return candidates.sorted { lhs, rhs in
            let leftName = lhs.nameOrAddress ?? lhs.name ?? ""
            let rightName = rhs.nameOrAddress ?? rhs.name ?? ""

            if lhs.isConnected() != rhs.isConnected() {
                return lhs.isConnected()
            }

            if leftName.hasPrefix("LE_") != rightName.hasPrefix("LE_") {
                return !leftName.hasPrefix("LE_")
            }

            return leftName < rightName
        }.first
    }

    private func findSonyService(on device: IOBluetoothDevice, uuid: IOBluetoothSDPUUID) -> IOBluetoothSDPServiceRecord? {
        if let service = device.getServiceRecord(for: uuid) {
            Log.debug("Sony service found in cached SDP records")
            return service
        }

        Log.debug("Sony service absent from cache; starting SDP query")
        let queryStatus = device.performSDPQuery(nil, uuids: [uuid])
        Log.debug("performSDPQuery status=\(queryStatus)")

        guard queryStatus == kIOReturnSuccess else { return nil }

        for attempt in 1...30 {
            Thread.sleep(forTimeInterval: 0.1)
            if let service = device.getServiceRecord(for: uuid) {
                Log.debug("Sony service found after SDP poll \(attempt)")
                return service
            }
        }

        return nil
    }

    private func logPairedDevices() {
        let devices = IOBluetoothDevice.pairedDevices() as? [IOBluetoothDevice] ?? []
        Log.debug("Paired Bluetooth devices: \(devices.count)")
        for device in devices {
            let name = device.nameOrAddress ?? device.name ?? "<unknown>"
            Log.debug("paired name=\(name), connected=\(device.isConnected()), address=\(device.addressString ?? "<unknown>")")
        }
    }

    // MARK: Sending (on `queue`)

    private func send(_ request: SonyRequest) {
        queue.async { [weak self] in
            self?.enqueue([request])
        }
    }

    private func enqueue(_ requests: [SonyRequest]) {
        guard channel != nil else {
            Log.debug("Ignoring request while not connected")
            return
        }
        // A newer request replaces a queued one with the same key and goes to the back, so the
        // order of the latest intents is kept (e.g. the EQ read-back stays after the last write).
        for request in requests {
            outbox.removeAll { $0.key == request.key }
            outbox.append(request)
        }
        sendNextRequest()
    }

    private func sendNextRequest() {
        guard inFlight == nil, !outbox.isEmpty else { return }
        inFlight = outbox.removeFirst()
        inFlightAttempts = 0
        transmitInFlight()
    }

    private func transmitInFlight() {
        guard let request = inFlight, let channel, channel.isOpen() else { return }
        inFlightAttempts += 1
        let packet = SonyProtocol.encode(request, sequence: sequence)
        Log.debug("Sending seq=\(sequence), attempt=\(inFlightAttempts), bytes=\(packet.xm4Hex)")
        write(packet, to: channel)

        let timer = DispatchWorkItem { [weak self] in self?.ackTimedOut() }
        ackTimer = timer
        queue.asyncAfter(deadline: .now() + Self.ackTimeout, execute: timer)
    }

    private func ackTimedOut() {
        guard inFlight != nil else { return }
        if inFlightAttempts < Self.maxAttempts {
            Log.debug("No ACK, resending")
            transmitInFlight()
        } else {
            Log.error("No ACK after \(Self.maxAttempts) attempts, dropping request")
            inFlight = nil
            sendNextRequest()
        }
    }

    private func handleAck(_ frame: SonyFrame) {
        guard inFlight != nil, frame.sequence != sequence else {
            Log.debug("Ignoring unexpected ACK seq=\(frame.sequence)")
            return
        }
        ackTimer?.cancel()
        ackTimer = nil
        sequence = frame.sequence
        inFlight = nil
        sendNextRequest()
    }

    private func write(_ packet: Data, to channel: IOBluetoothRFCOMMChannel) {
        let status = packet.withUnsafeBytes { rawBuffer -> IOReturn in
            guard let baseAddress = rawBuffer.baseAddress else { return kIOReturnBadArgument }
            return channel.writeSync(UnsafeMutableRawPointer(mutating: baseAddress), length: UInt16(packet.count))
        }
        if status != kIOReturnSuccess {
            Log.error("writeSync failed (\(status))")
        }
    }

    private func startBatteryRefresh() {
        batteryRefreshTimer?.cancel()
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + 60, repeating: 60)
        timer.setEventHandler { [weak self] in
            self?.enqueue([SonyProtocol.getBattery])
        }
        batteryRefreshTimer = timer
        timer.resume()
    }

    // MARK: Receiving (on `queue`)

    private func appendIncomingBytes(_ data: Data) {
        Log.debug("Received raw bytes: \(data.xm4Hex)")
        incomingBuffer.append(data)

        while let startIndex = incomingBuffer.firstIndex(of: 0x3e),
              let endIndex = incomingBuffer[(startIndex + 1)...].firstIndex(of: 0x3c) {
            let frameData = Data(incomingBuffer[startIndex...endIndex])
            incomingBuffer.removeSubrange(...endIndex)

            guard let frame = SonyProtocol.parseFrame(frameData) else {
                Log.debug("Dropping malformed frame: \(frameData.xm4Hex)")
                continue
            }
            handleIncoming(frame)
        }

        if incomingBuffer.count > 4096 {
            incomingBuffer.removeAll()
        }
    }

    private func handleIncoming(_ frame: SonyFrame) {
        Log.debug("Parsed frame type=\(frame.dataType), seq=\(frame.sequence), payload=\(frame.payload.xm4Hex)")

        if frame.dataType == SonyProtocol.ack {
            handleAck(frame)
            return
        }

        if let channel, channel.isOpen() {
            write(SonyProtocol.acknowledgement(for: frame), to: channel)
        }

        // The headset resends a frame whose ACK it missed.
        guard frame != lastIncomingFrame else {
            Log.debug("Ignoring retransmitted frame")
            return
        }
        lastIncomingFrame = frame

        DispatchQueue.main.async {
            self.apply(frame)
        }
    }

    // MARK: State (on main)

    private func apply(_ frame: SonyFrame) {
        var updated = settings
        let observedMode = SonyProtocol.decode(frame, into: &updated)
        if updated != settings {
            settings = updated
        }
        if let observedMode {
            setObservedMode(observedMode)
        }
    }

    private func setObservedMode(_ observedMode: SonyMode) {
        if let pendingMode, let pendingModeExpiresAt {
            if Date() < pendingModeExpiresAt, !observedMode.hasSameModeKind(as: pendingMode) {
                Log.debug("Ignoring stale observed mode \(observedMode.title); pending \(pendingMode.title)")
                onStateChange?(connectionState)
                return
            }

            self.pendingMode = nil
            self.pendingModeExpiresAt = nil
        }

        if case let .ambient(level, focusOnVoice) = observedMode {
            lastAmbientLevel = level
            lastFocusOnVoice = focusOnVoice
        }

        if mode != observedMode {
            mode = observedMode
        } else {
            onStateChange?(connectionState)
        }
    }
}

extension SonyBluetoothClient: IOBluetoothRFCOMMChannelDelegate {
    func rfcommChannelData(_ rfcommChannel: IOBluetoothRFCOMMChannel!, data dataPointer: UnsafeMutableRawPointer!, length dataLength: Int) {
        guard let dataPointer, dataLength > 0 else { return }
        let data = Data(bytes: dataPointer, count: dataLength)
        queue.async { [weak self] in
            self?.appendIncomingBytes(data)
        }
    }

    func rfcommChannelClosed(_ rfcommChannel: IOBluetoothRFCOMMChannel!) {
        Log.info("Disconnected")
        queue.async { [weak self] in
            self?.resetConnection()
        }
    }
}

private extension SonyMode {
    func hasSameModeKind(as other: SonyMode) -> Bool {
        switch (self, other) {
        case (.noiseCancelling, .noiseCancelling), (.windNoiseReduction, .windNoiseReduction), (.ambient, .ambient), (.off, .off):
            return true
        default:
            return false
        }
    }
}
