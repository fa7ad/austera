import AppKit

/// Speak-to-Chat, Equalizer, Headset Settings submenus and the NC Optimizer item.
final class HeadsetSettingsMenu {
    weak var client: SonyBluetoothClient?

    private let speakToChatItem = NSMenuItem(title: "Speak-to-Chat", action: nil, keyEquivalent: "")
    private let equalizerItem = NSMenuItem(title: "Equalizer", action: nil, keyEquivalent: "")
    private let settingsItem = NSMenuItem(title: "Headset Settings", action: nil, keyEquivalent: "")
    private var optimizerItem: ActionItem!

    private var speakToChatEnabledItem: ActionItem!
    private var speakToChatFocusItem: ActionItem!
    private var sensitivityItems: [(SpeakToChatConfig.Sensitivity, ActionItem)] = []
    private var timeoutItems: [(SpeakToChatConfig.Timeout, ActionItem)] = []
    private var presetItems: [(UInt8, ActionItem)] = []
    private var toggleItems: [(HeadsetToggle, ActionItem)] = []
    private let bandsView = EqualizerBandsView()
    private var settings = HeadsetSettings()

    var items: [NSMenuItem] { [speakToChatItem, equalizerItem, settingsItem, optimizerItem] }

    init() {
        optimizerItem = ActionItem("Optimize Noise Cancelling") { [weak self] in self?.client?.toggleOptimizer() }

        speakToChatEnabledItem = ActionItem("Speak-to-Chat") { [weak self] in
            guard let self else { return }
            self.client?.setSpeakToChat(!(self.settings.speakToChat ?? false))
        }
        speakToChatFocusItem = ActionItem("Focus on Voice") { [weak self] in
            self?.updateSpeakToChatConfig { $0.focusOnVoice.toggle() }
        }
        sensitivityItems = SpeakToChatConfig.Sensitivity.allCases.map { sensitivity in
            (sensitivity, ActionItem(sensitivity.title) { [weak self] in
                self?.updateSpeakToChatConfig { $0.sensitivity = sensitivity }
            })
        }
        timeoutItems = SpeakToChatConfig.Timeout.allCases.map { timeout in
            (timeout, ActionItem(timeout.title) { [weak self] in
                self?.updateSpeakToChatConfig { $0.timeout = timeout }
            })
        }
        var speakToChatItems: [NSMenuItem] = [speakToChatEnabledItem, .separator(), header("Voice Detection Sensitivity")]
        speakToChatItems += sensitivityItems.map(\.1)
        speakToChatItems += [.separator(), header("End Speak-to-Chat")]
        speakToChatItems += timeoutItems.map(\.1)
        speakToChatItems += [.separator(), speakToChatFocusItem]
        speakToChatItem.submenu = makeMenu(speakToChatItems)

        presetItems = Equalizer.presets.map { preset in
            (preset.code, ActionItem(preset.title) { [weak self] in self?.client?.setEqualizerPreset(preset.code) })
        }
        bandsView.onChange = { [weak self] index, value, finished in
            self?.client?.setEqualizerBand(index, to: value, finished: finished)
        }
        let bandsItem = NSMenuItem()
        bandsItem.view = bandsView
        equalizerItem.submenu = makeMenu(presetItems.map(\.1) + [.separator(), bandsItem])

        toggleItems = HeadsetToggle.allCases.map { toggle in
            (toggle, ActionItem(toggle.title) { [weak self] in
                guard let self else { return }
                self.client?.setToggle(toggle, !(self.settings[keyPath: toggle.keyPath] ?? false))
            })
        }
        settingsItem.submenu = makeMenu(toggleItems.map(\.1))
    }

    func refresh(settings: HeadsetSettings, connected: Bool) {
        self.settings = settings

        let config = settings.speakToChatConfig
        speakToChatItem.isEnabled = connected && (settings.speakToChat != nil || config != nil)
        speakToChatEnabledItem.isEnabled = settings.speakToChat != nil
        speakToChatEnabledItem.state = settings.speakToChat == true ? .on : .off
        speakToChatFocusItem.isEnabled = config != nil
        speakToChatFocusItem.state = config?.focusOnVoice == true ? .on : .off
        for (sensitivity, item) in sensitivityItems {
            item.isEnabled = config != nil
            item.state = config?.sensitivity == sensitivity ? .on : .off
        }
        for (timeout, item) in timeoutItems {
            item.isEnabled = config != nil
            item.state = config?.timeout == timeout ? .on : .off
        }

        equalizerItem.isEnabled = connected && settings.equalizer != nil
        for (code, item) in presetItems {
            item.state = settings.equalizer?.preset == code ? .on : .off
        }
        if let equalizer = settings.equalizer {
            bandsView.update(bands: equalizer.bands)
        }

        settingsItem.isEnabled = connected && toggleItems.contains { settings[keyPath: $0.0.keyPath] != nil }
        for (toggle, item) in toggleItems {
            let value = settings[keyPath: toggle.keyPath]
            item.isEnabled = value != nil
            item.state = value == true ? .on : .off
        }

        optimizerItem.isEnabled = connected
        optimizerItem.title = optimizerTitle(settings.optimizer)
    }

    private func updateSpeakToChatConfig(_ change: (inout SpeakToChatConfig) -> Void) {
        guard var config = settings.speakToChatConfig else { return }
        change(&config)
        client?.setSpeakToChatConfig(config)
    }

    private func optimizerTitle(_ status: OptimizerStatus?) -> String {
        switch status {
        case .wearingCondition: return "Stop NC Optimizer (checking fit…)"
        case .atmosphericPressure: return "Stop NC Optimizer (measuring air pressure…)"
        case .analyzing: return "Stop NC Optimizer (optimizing…)"
        case .finished: return "Optimize Noise Cancelling (done)"
        case .notRunning, nil: return "Optimize Noise Cancelling"
        }
    }

    private func makeMenu(_ items: [NSMenuItem]) -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        items.forEach(menu.addItem)
        return menu
    }

    private func header(_ title: String) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        item.isEnabled = false
        return item
    }
}

private final class ActionItem: NSMenuItem {
    private let handler: () -> Void

    init(_ title: String, handler: @escaping () -> Void) {
        self.handler = handler
        super.init(title: title, action: #selector(run), keyEquivalent: "")
        target = self
    }

    required init(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    @objc private func run() {
        handler()
    }
}

/// Clear Bass plus the five EQ bands as vertical sliders, -10...10.
private final class EqualizerBandsView: NSView {
    private static let titles = ["Bass", "400", "1k", "2.5k", "6.3k", "16k"]

    /// Band index, value, and whether the slider was released.
    var onChange: ((Int, Int, Bool) -> Void)?
    private var sliders: [NSSlider] = []
    private var valueLabels: [NSTextField] = []
    private var values = [Int](repeating: 0, count: titles.count)

    init() {
        super.init(frame: NSRect(x: 0, y: 0, width: 330, height: 150))
        let columnWidth = (bounds.width - 32) / CGFloat(Self.titles.count)

        for (index, title) in Self.titles.enumerated() {
            let x = 16 + CGFloat(index) * columnWidth

            let valueLabel = label("0", frame: NSRect(x: x, y: 126, width: columnWidth, height: 16))
            let slider = NSSlider(value: 0, minValue: -10, maxValue: 10, target: self, action: #selector(sliderChanged(_:)))
            slider.isVertical = true
            slider.numberOfTickMarks = 5
            slider.tag = index
            slider.frame = NSRect(x: x + (columnWidth - 24) / 2, y: 26, width: 24, height: 96)
            let nameLabel = label(title, frame: NSRect(x: x, y: 6, width: columnWidth, height: 16))

            [valueLabel, slider, nameLabel].forEach(addSubview)
            sliders.append(slider)
            valueLabels.append(valueLabel)
        }
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    func update(bands: [Int]) {
        for (index, value) in bands.prefix(sliders.count).enumerated() {
            values[index] = value
            sliders[index].integerValue = value
            valueLabels[index].stringValue = value > 0 ? "+\(value)" : "\(value)"
        }
    }

    @objc private func sliderChanged(_ sender: NSSlider) {
        let value = Int(sender.doubleValue.rounded())
        // In a menu the release event isn't NSApp.currentEvent, so ask the hardware state.
        let released = NSEvent.pressedMouseButtons & 1 == 0
        // A drag fires on every mouse move; only report changed values, plus the release.
        guard value != values[sender.tag] || released else { return }
        values[sender.tag] = value
        valueLabels[sender.tag].stringValue = value > 0 ? "+\(value)" : "\(value)"
        onChange?(sender.tag, value, released)
    }

    private func label(_ text: String, frame: NSRect) -> NSTextField {
        let field = NSTextField(labelWithString: text)
        field.font = .monospacedDigitSystemFont(ofSize: 11, weight: .medium)
        field.textColor = .secondaryLabelColor
        field.alignment = .center
        field.frame = frame
        return field
    }
}
