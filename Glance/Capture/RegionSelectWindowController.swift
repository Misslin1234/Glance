import AppKit
import CoreGraphics

@MainActor
final class RegionSelectWindowController: RegionSelectPort {
    private struct Overlay {
        let display: CaptureDisplay
        let window: RegionOverlayPanel
        let view: RegionSelectOverlayView
    }

    private let mouseLocation: () -> NSPoint
    private var overlays: [Overlay] = []
    private var continuation: CheckedContinuation<RegionSelection?, Never>?
    private var transactionID: UUID?
    private var session: RegionSelectionSession?
    private var lastActivatedDisplayID: CGDirectDisplayID?
    private var eventMonitor: Any?
    private var lifecycleObservers: [(NotificationCenter, NSObjectProtocol)] = []
    private var cursorActive = false
    private(set) var lockedBorderWindow: RegionOverlayPanel?

    init(mouseLocation: @escaping () -> NSPoint = { NSEvent.mouseLocation }) {
        self.mouseLocation = mouseLocation
    }

    isolated deinit {
        cancelSelection()
        hideLockedRegion()
    }

    func selectRegion(in screens: [FrozenScreen]) async -> RegionSelection? {
        guard !Task.isCancelled else { return nil }
        cancelSelection()
        let id = UUID()
        return await withTaskCancellationHandler {
            guard !Task.isCancelled else { return nil }
            return await withCheckedContinuation { begin(screens, id: id, continuation: $0) }
        } onCancel: {
            Task { @MainActor [weak self] in self?.finish(nil, id: id) }
        }
    }

    private func begin(
        _ screens: [FrozenScreen],
        id: UUID,
        continuation: CheckedContinuation<RegionSelection?, Never>
    ) {
        guard !screens.isEmpty,
              Set(screens.map { $0.display.id }).count == screens.count,
              screens.allSatisfy({ $0.image != nil && $0.display.isUsable }) else {
            continuation.resume(returning: nil)
            return
        }
        self.continuation = continuation
        transactionID = id
        lastActivatedDisplayID = nil
        var initialSession = RegionSelectionSession(screens: screens)
        for screen in screens {
            let display = screen.display
            let view = RegionSelectOverlayView(
                frame: NSRect(origin: .zero, size: display.frame.size),
                display: display,
                frozenImage: screen.image
            )
            let panel = RegionOverlayPanel(
                contentRect: display.frame,
                level: .screenSaver,
                canBecomeKey: true,
                acceptsMouseMoved: true,
                contentView: view
            )
            view.onEvent = { [weak self] input in self?.apply(input, id: id) }
            overlays.append(Overlay(display: display, window: panel, view: view))
        }
        eventMonitor = NSEvent.addLocalMonitorForEvents(matching: [
            .mouseMoved, .leftMouseDragged, .leftMouseUp, .rightMouseDown, .keyDown, .keyUp,
        ]) { [weak self] event in
            MainActor.assumeIsolated { self?.route(event, id: id) ?? false } ? nil : event
        }
        installLifecycleObservers(for: id)
        NSApp.activate(ignoringOtherApps: true)
        NSCursor.crosshair.set()
        cursorActive = true
        overlays.forEach { $0.window.orderFrontRegardless() }
        initialSession.hover(atGlobalPoint: mouseLocation())
        session = initialSession
        syncOverlays()
    }

    private func installLifecycleObservers(for id: UUID) {
        removeLifecycleObservers()
        let workspaceCenter = NSWorkspace.shared.notificationCenter
        let workspaceNames: [Notification.Name] = [
            NSWorkspace.activeSpaceDidChangeNotification,
            NSWorkspace.willSleepNotification,
            NSWorkspace.screensDidSleepNotification,
            NSWorkspace.sessionDidResignActiveNotification,
        ]
        for name in workspaceNames {
            let observer = workspaceCenter.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.finish(nil, id: id) }
            }
            lifecycleObservers.append((workspaceCenter, observer))
        }
        let appCenter = NotificationCenter.default
        let resignObserver = appCenter.addObserver(
            forName: NSApplication.didResignActiveNotification,
            object: NSApp,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.finish(nil, id: id) }
        }
        lifecycleObservers.append((appCenter, resignObserver))
    }

    private func removeLifecycleObservers() {
        for (center, observer) in lifecycleObservers {
            center.removeObserver(observer)
        }
        lifecycleObservers.removeAll()
    }

    private func apply(_ input: RegionSelectionSession.Input, id: UUID) {
        guard transactionID == id, var currentSession = session else { return }
        let outcome = currentSession.handle(input)
        session = currentSession
        switch outcome {
        case .ongoing: syncOverlays()
        case .cancelled: finish(nil, id: id)
        case .finished(let selection): finish(selection, id: id)
        }
    }

    private func syncOverlays() {
        guard let session else { return }
        for overlay in overlays {
            overlay.view.apply(session.overlayPresentation(for: overlay.display.id))
        }
        if let activeID = session.activeDisplayID,
           let activeOverlay = overlays.first(where: { $0.display.id == activeID }),
           activeID != lastActivatedDisplayID || !activeOverlay.window.isKeyWindow {
            lastActivatedDisplayID = activeID
            activeOverlay.window.makeKey()
            activeOverlay.window.makeFirstResponder(activeOverlay.view)
        }
    }

    private func route(_ event: NSEvent, id: UUID) -> Bool {
        guard transactionID == id, let currentSession = session else { return false }
        if let input = RegionSelectOverlayView.keyInput(for: event) {
            apply(input, id: id)
            return true
        }
        let point = event.window?.convertPoint(toScreen: event.locationInWindow) ?? mouseLocation()
        if event.type == .mouseMoved, currentSession.boundDisplayID == nil {
            apply(.hover(point), id: id)
            return overlays.contains { $0.window === event.window }
        }
        guard currentSession.boundDisplayID != nil else { return false }
        switch event.type {
        case .leftMouseDragged:
            apply(.mouseDragged(point), id: id)
            return true
        case .leftMouseUp:
            apply(.mouseUp(point), id: id)
            return true
        default:
            return false
        }
    }

    func cancelSelection() {
        guard let transactionID else { return }
        finish(nil, id: transactionID)
    }

    func showLockedRegion(
        _ rect: CGRect,
        on display: CaptureDisplay,
        onMove: @escaping (CGRect) -> Void,
        onClose: @escaping () -> Void
    ) {
        hideLockedRegion()
        guard let borderState = RegionSelectionSession.LockedBorder(rect: rect, in: display) else { return }
        let view = RegionLockBorderView(border: borderState)
        let panel = RegionOverlayPanel(
            contentRect: borderState.frame,
            level: .floating,
            canBecomeKey: false,
            contentView: view
        )
        view.onMove = onMove
        view.onClose = { [weak self] in
            self?.hideLockedRegion()
            onClose()
        }
        lockedBorderWindow = panel
        panel.orderFrontRegardless()
    }

    func hideLockedRegion() {
        guard let panel = lockedBorderWindow else { return }
        lockedBorderWindow = nil
        (panel.contentView as? RegionLockBorderView)?.teardown()
        Self.closePanel(panel)
    }

    private func finish(_ selection: RegionSelection?, id: UUID) {
        guard transactionID == id else { return }
        transactionID = nil
        session = nil
        lastActivatedDisplayID = nil
        removeLifecycleObservers()
        if let eventMonitor {
            NSEvent.removeMonitor(eventMonitor)
            self.eventMonitor = nil
        }
        let finished = overlays
        overlays = []
        for overlay in finished {
            overlay.view.releaseImage()
            Self.closePanel(overlay.window)
        }
        if cursorActive {
            NSCursor.arrow.set()
            cursorActive = false
        }
        let pending = continuation
        continuation = nil
        pending?.resume(returning: selection)
    }

    private static func closePanel(_ panel: NSWindow) {
        panel.orderOut(nil)
        panel.makeFirstResponder(nil)
        panel.contentView = nil
        panel.close()
    }
}
