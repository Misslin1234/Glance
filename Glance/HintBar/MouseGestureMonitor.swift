import AppKit
import CoreGraphics

@MainActor
final class MouseGestureMonitor {
    var onGestureDown: ((CGPoint, Int, Bool) -> Void)?
    var onGestureUp: ((CGPoint) -> Void)?
    var onLocalDown: ((CGPoint) -> Void)?
    var onMouseMoved: ((CGPoint) -> Void)?
    var onScroll: (() -> Void)?
    var onDismissInteraction: (() -> Void)?

    private var gestureMonitors: [Any] = []
    private var ambientMonitors: [Any] = []
    private var ambientWorkspaceObservers: [NSObjectProtocol] = []
    private(set) var isStarted = false
    private(set) var isAmbientActive = false

    var hasLiveAmbientMonitors: Bool { !ambientMonitors.isEmpty || !ambientWorkspaceObservers.isEmpty }

    isolated deinit {
        stop()
    }

    func start() {
        guard !isStarted else { return }
        let globalGesture = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .leftMouseUp]) { [weak self] event in
            let point = Self.screenLocation(of: event)
            let clickCount = event.clickCount
            let shift = event.modifierFlags.contains(.shift)
            let isDown = event.type == .leftMouseDown
            MainActor.assumeIsolated {
                guard let self else { return }
                let location = point ?? NSEvent.mouseLocation
                if isDown { self.onGestureDown?(location, clickCount, shift) }
                else { self.onGestureUp?(location) }
            }
        }
        gestureMonitors = [globalGesture].compactMap { $0 }
        isStarted = true
        installAmbientMonitorsIfNeeded()
    }

    func stop() {
        (gestureMonitors + ambientMonitors).forEach(NSEvent.removeMonitor)
        gestureMonitors = []
        ambientMonitors = []
        removeAmbientWorkspaceObservers()
        isStarted = false
        isAmbientActive = false
    }

    func startAmbient() {
        isAmbientActive = true
        installAmbientMonitorsIfNeeded()
    }

    func stopAmbient() {
        ambientMonitors.forEach(NSEvent.removeMonitor)
        ambientMonitors = []
        removeAmbientWorkspaceObservers()
        isAmbientActive = false
    }

    private func installAmbientMonitorsIfNeeded() {
        guard isStarted, isAmbientActive, !hasLiveAmbientMonitors else { return }
        let globalAmbient = NSEvent.addGlobalMonitorForEvents(
            matching: [.mouseMoved, .scrollWheel, .rightMouseDown, .otherMouseDown]
        ) { [weak self] event in
            let point = Self.screenLocation(of: event)
            let type = event.type
            MainActor.assumeIsolated {
                guard let self else { return }
                switch type {
                case .scrollWheel: self.onScroll?()
                case .rightMouseDown, .otherMouseDown: self.onDismissInteraction?()
                default: self.onMouseMoved?(point ?? NSEvent.mouseLocation)
                }
            }
        }
        let local = NSEvent.addLocalMonitorForEvents(
            matching: [.leftMouseDown, .rightMouseDown, .mouseMoved, .scrollWheel, .keyDown]
        ) { [weak self] event in
            let point = Self.screenLocation(of: event)
            let type = event.type
            MainActor.assumeIsolated {
                guard let self else { return }
                switch type {
                case .leftMouseDown: self.onLocalDown?(point ?? NSEvent.mouseLocation)
                case .scrollWheel: self.onScroll?()
                case .rightMouseDown, .keyDown: self.onDismissInteraction?()
                default: self.onMouseMoved?(point ?? NSEvent.mouseLocation)
                }
            }
            return event
        }
        ambientMonitors = [globalAmbient, local].compactMap { $0 }

        let center = NSWorkspace.shared.notificationCenter
        let appSwitch = center.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            let activatedPID = (notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)?
                .processIdentifier
            guard activatedPID != ProcessInfo.processInfo.processIdentifier else { return }
            MainActor.assumeIsolated { self?.onDismissInteraction?() }
        }
        let spaceSwitch = center.addObserver(
            forName: NSWorkspace.activeSpaceDidChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.onDismissInteraction?() }
        }
        ambientWorkspaceObservers = [appSwitch, spaceSwitch]
    }

    private func removeAmbientWorkspaceObservers() {
        let center = NSWorkspace.shared.notificationCenter
        ambientWorkspaceObservers.forEach { center.removeObserver($0) }
        ambientWorkspaceObservers = []
    }

    private static func screenLocation(of event: NSEvent) -> CGPoint? {
        guard let cg = event.cgEvent,
              let primaryTopY = NSScreen.screens.first?.frame.maxY else { return nil }
        return CGPoint(x: cg.location.x, y: primaryTopY - cg.location.y)
    }
}
