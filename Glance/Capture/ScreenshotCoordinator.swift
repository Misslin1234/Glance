import AppKit
import Observation

struct CaptureDisplay: Equatable, Sendable {
    let id: CGDirectDisplayID
    let frame: CGRect
    let scale: CGFloat

    var isUsable: Bool {
        id != 0 && RegionClamp.isFinite(frame) && frame.width > 0 && frame.height > 0 && scale.isFinite && scale > 0
    }

    static var current: [CaptureDisplay] {
        NSScreen.screens.compactMap { screen in
            guard let id = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID else { return nil }
            return CaptureDisplay(id: id, frame: screen.frame, scale: screen.backingScaleFactor)
        }
    }
}

struct RegionSelection: Equatable {
    enum Action: Equatable { case capture, lock }

    let displayID: CGDirectDisplayID
    let globalRect: CGRect
    let action: Action

    init(displayID: CGDirectDisplayID, globalRect: CGRect, action: Action = .capture) {
        self.displayID = displayID
        self.globalRect = globalRect
        self.action = action
    }
}

@MainActor
protocol RegionSelectPort {
    func selectRegion(in screens: [FrozenScreen]) async -> RegionSelection?
    func cancelSelection()
    func showLockedRegion(
        _ rect: CGRect,
        on display: CaptureDisplay,
        onMove: @escaping (CGRect) -> Void,
        onClose: @escaping () -> Void
    )
    func hideLockedRegion()
}

@MainActor
protocol ScreenCapturePort {
    func isAuthorized() -> Bool
    func captureDisplays(_ layout: [CaptureDisplay]) async -> [FrozenScreen]?
}

@Observable
@MainActor
final class ScreenshotCoordinator {
    private static let layoutChangedMessage = "显示器已变更，请重新截图"
    private static let invalidSelectionMessage = "选区越界或裁图失败，请重新截图"

    private struct LockedRegionState: Equatable {
        let display: CaptureDisplay
        var globalRect: CGRect
        let layout: [CaptureDisplay]
    }

    private let capture: any ScreenCapturePort
    private let regionSelect: any RegionSelectPort
    private let isEnabled: () -> Bool
    private let presentImage: (CapturedImage, CGRect?) -> Void
    private let presentOutcome: (CaptureOutcome) -> Void
    private let arbiter: IntentArbiter
    private let preWarm: (any ConnectionPreWarmPort)?
    private let displays: () -> [CaptureDisplay]
    private var frozenScreens: [FrozenScreen] = []
    private var activeToken: IntentArbiter.Token?
    private var activeDisplays: [CaptureDisplay]?
    private var lockedRegion: LockedRegionState?
    private var screenObserver: NSObjectProtocol?

    var isRegionLocked: Bool { lockedRegion != nil }

    init(
        capture: any ScreenCapturePort,
        regionSelect: any RegionSelectPort,
        arbiter: IntentArbiter = IntentArbiter(),
        preWarm: (any ConnectionPreWarmPort)? = nil,
        isEnabled: @escaping () -> Bool = { true },
        displays: @escaping () -> [CaptureDisplay] = { CaptureDisplay.current },
        presentImage: @escaping (CapturedImage, CGRect?) -> Void,
        presentOutcome: @escaping (CaptureOutcome) -> Void
    ) {
        self.capture = capture
        self.regionSelect = regionSelect
        self.arbiter = arbiter
        self.preWarm = preWarm
        self.isEnabled = isEnabled
        self.displays = displays
        self.presentImage = presentImage
        self.presentOutcome = presentOutcome
        screenObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.screenParametersChanged() }
        }
    }

    isolated deinit {
        if let screenObserver { NotificationCenter.default.removeObserver(screenObserver) }
    }

    func unlockRegion() {
        let hadLock = lockedRegion != nil
        lockedRegion = nil
        regionSelect.hideLockedRegion()
        if activeToken != nil || hadLock { arbiter.invalidate(.screenshotCapture) }
    }

    func selectAndTranslate() {
        guard isEnabled() else { arbiter.invalidate(.screenshotCapture); return }
        arbiter.arbitrate(.screenshotCapture)
        if let locked = lockedRegion { recaptureLockedRegion(locked); return }
        guard capture.isAuthorized() else { presentOutcome(.failed(.screenRecordingPermission)); return }
        let layout = displays()
        guard !layout.isEmpty else { return fail("没有可用显示器，请重新截图") }
        guard layout.allSatisfy(\.isUsable), Set(layout.map(\.id)).count == layout.count else {
            return fail("显示器范围或缩放已失效，请重新截图")
        }
        runOperation(layout: layout) { [weak self] token in
            guard let self, let screens = await self.captureScreens(layout, token: token, layout: layout) else { return }
            self.frozenScreens = screens
            let selection = await self.regionSelect.selectRegion(in: screens)
            guard self.isValid(token, layout: layout), let selection else { return }
            let rect = selection.globalRect
            guard RegionClamp.isFinite(rect),
                  let frozen = self.frozenScreens.first(where: { $0.display.id == selection.displayID }),
                  RegionClamp.contains(frozen.display.frame, rect: rect) else {
                return self.fail(Self.invalidSelectionMessage)
            }
            let clipped = rect.intersection(frozen.display.frame)
            guard RegionClamp.isMeaningful(clipped, minimum: 6) else { return }
            if selection.action == .lock {
                let display = frozen.display
                self.clearSelection()
                self.lockedRegion = LockedRegionState(display: display, globalRect: clipped, layout: layout)
                self.regionSelect.showLockedRegion(
                    clipped,
                    on: display,
                    onMove: { [weak self] moved in self?.updateLockedRegion(moved, on: display) },
                    onClose: { [weak self] in self?.unlockRegion() }
                )
                return
            }
            self.cropAndPresent(from: frozen, rect: clipped)
        }
    }

    private func recaptureLockedRegion(_ locked: LockedRegionState) {
        let currentLayout = displays()
        guard currentLayout == locked.layout, locked.display.isUsable, currentLayout.contains(locked.display) else {
            unlockRegion()
            return fail(Self.layoutChangedMessage)
        }
        guard capture.isAuthorized() else { presentOutcome(.failed(.screenRecordingPermission)); return }
        let rect = locked.globalRect
        guard RegionClamp.isFinite(rect), RegionClamp.isMeaningful(rect, minimum: 6),
              RegionClamp.contains(locked.display.frame, rect: rect) else {
            unlockRegion()
            return fail(Self.invalidSelectionMessage)
        }
        runOperation(layout: locked.layout) { [weak self] token in
            guard let self,
                  let screens = await self.captureScreens([locked.display], token: token, layout: locked.layout),
                  let frozen = screens.first else { return }
            self.frozenScreens = screens
            self.cropAndPresent(from: frozen, rect: rect)
        }
    }

    private func runOperation(layout: [CaptureDisplay], body: @escaping (IntentArbiter.Token) async -> Void) {
        preWarm?.preWarm()
        let token = arbiter.begin(.screenshotCapture, nature: .teardownable)
        activeToken = token
        activeDisplays = layout
        let task = Task { [weak self] in
            guard let self else { return }
            defer {
                self.arbiter.settle(token)
                if self.activeToken == token { self.clearSelection() }
            }
            await body(token)
        }
        arbiter.armTeardown(token) { [weak self] in
            task.cancel()
            if self?.activeToken == token { self?.clearSelection() }
        }
    }

    private func captureScreens(
        _ targets: [CaptureDisplay],
        token: IntentArbiter.Token,
        layout: [CaptureDisplay]
    ) async -> [FrozenScreen]? {
        guard isValid(token, layout: layout) else { return nil }
        let screens = await capture.captureDisplays(targets)
        guard isValid(token, layout: layout) else {
            screens?.forEach { $0.releasePixels() }
            return nil
        }
        guard let screens, screens.count == targets.count,
              zip(screens, targets).allSatisfy({ $0.display == $1 && $0.image != nil }) else {
            screens?.forEach { $0.releasePixels() }
            arbiter.invalidate(.screenshotCapture)
            fail(nil)
            return nil
        }
        return screens
    }

    private func cropAndPresent(from frozen: FrozenScreen, rect: CGRect) {
        guard let image = frozen.crop(rect) else { return fail(Self.invalidSelectionMessage) }
        clearSelection()
        presentImage(image, rect)
    }

    private func fail(_ message: String?) {
        presentOutcome(.failed(.screenCaptureFailed(message)))
    }

    private func updateLockedRegion(_ rect: CGRect, on display: CaptureDisplay) {
        guard var current = lockedRegion, current.display == display,
              RegionClamp.isFinite(rect), RegionClamp.isMeaningful(rect, minimum: 6) else { return }
        let clamped = RegionClamp.translatedSelection(
            CGRect(origin: rect.origin, size: current.globalRect.size),
            by: .zero,
            within: display.frame
        )
        guard RegionClamp.contains(display.frame, rect: clamped) else { return }
        current.globalRect = clamped.intersection(display.frame)
        lockedRegion = current
    }

    private func isValid(_ token: IntentArbiter.Token, layout: [CaptureDisplay]) -> Bool {
        guard arbiter.isCurrent(token), activeToken == token, !Task.isCancelled, isEnabled() else { return false }
        guard displays() == layout else {
            screenParametersChanged()
            return false
        }
        guard capture.isAuthorized() else {
            arbiter.invalidate(.screenshotCapture)
            presentOutcome(.failed(.screenRecordingPermission))
            return false
        }
        return true
    }

    private func screenParametersChanged() {
        let current = displays()
        let activeChanged = activeToken.map { arbiter.isCurrent($0) && activeDisplays != current } ?? false
        let lockedChanged = lockedRegion.map { $0.layout != current } ?? false
        guard activeChanged || lockedChanged else { return }
        if lockedChanged {
            lockedRegion = nil
            regionSelect.hideLockedRegion()
        }
        arbiter.invalidate(.screenshotCapture)
        fail(Self.layoutChangedMessage)
    }

    private func clearSelection() {
        regionSelect.cancelSelection()
        frozenScreens.forEach { $0.releasePixels() }
        frozenScreens.removeAll()
        activeToken = nil
        activeDisplays = nil
    }
}
