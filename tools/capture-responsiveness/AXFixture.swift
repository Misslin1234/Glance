import AppKit

// 独立 AX 服务端。只包含固定测试文字；不读取用户窗口、剪贴板或凭据。
// 延迟发生在 AXSelectedText 的应答端，驱动端实际经历同步跨进程调用。
final class FixtureTextView: NSTextView {
    var delay: TimeInterval = 0
    var securityDelay: TimeInterval = 0
    var probePrefix = ""

    override func accessibilitySubrole() -> NSAccessibility.Subrole? {
        if securityDelay > 0 {
            try? Data().write(to: URL(fileURLWithPath: probePrefix + ".checking"))
            Thread.sleep(forTimeInterval: securityDelay)
        }
        if FileManager.default.fileExists(atPath: probePrefix + ".password") {
            return NSAccessibility.Subrole(rawValue: "AXSecureTextField")
        }
        return nil
    }

    override func accessibilitySelectedText() -> String? {
        if delay > 0 {
            try? Data().write(to: URL(fileURLWithPath: probePrefix + ".reading"))
            Thread.sleep(forTimeInterval: delay)
        }
        return "Fixed capture responsiveness fixture."
    }

    override func accessibilitySelectedTextRange() -> NSRange {
        NSRange(location: 0, length: 37)
    }
}

final class FixtureDelegate: NSObject, NSApplicationDelegate {
    var window: NSWindow!

    func applicationDidFinishLaunching(_ notification: Notification) {
        let arguments = CommandLine.arguments
        let view = FixtureTextView(frame: NSRect(x: 0, y: 0, width: 480, height: 160))
        view.probePrefix = arguments[2]
        view.string = "Fixed capture responsiveness fixture."
        view.delay = (Double(arguments[1]) ?? 0) / 1_000
        view.securityDelay = (Double(arguments[3]) ?? 0) / 1_000
        view.setAccessibilityIdentifier("capture-responsiveness-fixture")
        view.setSelectedRange(NSRange(location: 0, length: 37))
        window = NSWindow(
            contentRect: view.frame, styleMask: [.titled, .closable],
            backing: .buffered, defer: false
        )
        window.title = "Glance AX responsiveness fixture"
        window.contentView = view
        window.makeFirstResponder(view)
        window.orderFront(nil)
        // 不激活、不抢用户焦点。驱动端通过此 PID 的窗口树定位测试元素。
        try! String(ProcessInfo.processInfo.processIdentifier).write(
            toFile: arguments[2], atomically: true, encoding: .utf8
        )
    }
}

let app = NSApplication.shared
app.setActivationPolicy(.accessory)
let delegate = FixtureDelegate()
app.delegate = delegate
app.run()
