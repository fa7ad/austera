import AppKit

let app = NSApplication.shared
let delegate = AppDelegate()
// As the unit-test host, stay inert: no menu bar item, no Bluetooth connection.
if ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil {
    app.delegate = delegate
}
app.setActivationPolicy(.accessory)
app.run()
