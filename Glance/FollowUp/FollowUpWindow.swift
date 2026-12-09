import AppKit
import Carbon.HIToolbox
import Observation
import SwiftUI

final class OpticalStudyWindow: NSWindow {
    var onFocusComposerShortcut: (() -> Void)?
    var onEscapeWhileStreaming: (() -> Bool)?
    var onCommandReturn: (() -> Void)?

    private var isComposingMarkedText: Bool {
        (firstResponder as? NSTextView)?.hasMarkedText() == true
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard event.type == .keyDown else { return super.performKeyEquivalent(with: event) }
        let modifiers = event.modifierFlags.intersection([.command, .option, .control, .shift])
        let asciiChar = PanelKeyRouting.asciiShortcutCharacter(from: event)
        if modifiers == .command, (asciiChar == "l" || (asciiChar == nil && Int(event.keyCode) == kVK_ANSI_L)) {
            onFocusComposerShortcut?()
            focusComposerIfPresent()
            return true
        }
        if modifiers == .command,
           (asciiChar == "c" || (asciiChar == nil && event.keyCode == PanelKeyRouting.cKeyCode)),
           (firstResponder as? NSTextView)?.isEditable != true {
            let changeCountBefore = NSPasteboard.general.changeCount
            let handled = super.performKeyEquivalent(with: event)
            if handled, NSPasteboard.general.changeCount != changeCountBefore {
                PanelKeyRouting.sanitizePasteboardStringIfNeeded(.general)
            }
            return handled
        }
        switch (Int(event.keyCode), modifiers) {
        case (kVK_Return, .command), (kVK_ANSI_KeypadEnter, .command):
            guard !isComposingMarkedText else { return super.performKeyEquivalent(with: event) }
            onCommandReturn?()
            return true
        case (Int(PanelKeyRouting.escapeKeyCode), []):
            guard !isComposingMarkedText, onEscapeWhileStreaming?() == true else {
                return super.performKeyEquivalent(with: event)
            }
            return true
        default:
            return super.performKeyEquivalent(with: event)
        }
    }

    override func cancelOperation(_ sender: Any?) {
        if !isComposingMarkedText, onEscapeWhileStreaming?() == true { return }
        super.cancelOperation(sender)
    }

    @discardableResult
    func focusComposerIfPresent() -> Bool {
        contentView?.layoutSubtreeIfNeeded()
        guard let editor = Self.findComposerTextView(in: contentView) else { return false }
        return firstResponder === editor || makeFirstResponder(editor)
    }

    private static func findComposerTextView(in view: NSView?) -> OpticalComposerTextView? {
        guard let view else { return nil }
        return (view as? OpticalComposerTextView) ?? view.subviews.lazy.compactMap(findComposerTextView).first
    }
}

@MainActor
@Observable
final class FollowUpWindowController {
    private struct WindowRecord {
        let session: FollowUpSession
        let window: NSWindow
        let focusRequest: FollowUpFocusRequest
        let windowDelegate: FollowUpWindowDelegate
        let resultID: UUID
    }

    private var records: [WindowRecord] = []
    private let port: any FollowUpPort
    private let settingsForProvider: (UUID?) -> StrictProviderSettings
    private let readingTextSize: () -> ReadingTextSize
    private let configureProvider: (UUID?) -> Void
    private let preWarm: (any ConnectionPreWarmPort)?

    init(
        port: any FollowUpPort = TranslationService(),
        settingsForProvider: @escaping (UUID?) -> StrictProviderSettings = { _ in .serviceUnavailable },
        readingTextSize: @escaping () -> ReadingTextSize = { .standard },
        configureProvider: @escaping (UUID?) -> Void = { _ in },
        preWarm: (any ConnectionPreWarmPort)? = nil
    ) {
        self.port = port
        self.settingsForProvider = settingsForProvider
        self.readingTextSize = readingTextSize
        self.configureProvider = configureProvider
        self.preWarm = preWarm
    }

    var openResultIDs: [UUID] { records.map(\.resultID) }

    func open(seed: FollowUpSeed) {
        preWarm?.preWarm()
        if let existing = records.first(where: { $0.resultID == seed.resultID }) {
            existing.focusRequest.request()
            activate(existing.window)
            return
        }
        let session = FollowUpSession(seed: seed, port: port, settingsForProvider: settingsForProvider)
        let focusRequest = FollowUpFocusRequest()
        let windowDelegate = FollowUpWindowDelegate { [weak self] in
            self?.close(resultID: seed.resultID)
        }
        let window = makeWindow(session: session, focusRequest: focusRequest, delegate: windowDelegate)
        records.append(WindowRecord(
            session: session, window: window, focusRequest: focusRequest,
            windowDelegate: windowDelegate, resultID: seed.resultID
        ))
        focusRequest.request()
        activate(window)
    }

    private func close(resultID: UUID) {
        guard let index = records.firstIndex(where: { $0.resultID == resultID }) else { return }
        let record = records.remove(at: index)
        record.session.close()
        record.window.delegate = nil
        record.window.contentViewController = nil
    }

    private func makeWindow(
        session: FollowUpSession,
        focusRequest: FollowUpFocusRequest,
        delegate: FollowUpWindowDelegate
    ) -> NSWindow {
        let window = OpticalStudyWindow(contentViewController: NSHostingController(rootView: FollowUpWindowView(
            session: session,
            readingTextSize: readingTextSize,
            focusRequest: focusRequest,
            configureProvider: configureProvider
        )))
        window.styleMask = [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView]
        window.collectionBehavior = [.fullScreenAuxiliary]
        window.title = FollowUpSourcePresentation.windowTopicTitle(from: session.seed.originalText)
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.titlebarSeparatorStyle = .none
        window.isOpaque = false
        window.backgroundColor = .clear
        window.isMovableByWindowBackground = false
        window.setContentSize(DesignTokens.FollowUp.initialSize)
        window.contentMinSize = DesignTokens.FollowUp.minimumSize
        window.isReleasedWhenClosed = false
        window.delegate = delegate
        window.onFocusComposerShortcut = { focusRequest.request() }
        window.onEscapeWhileStreaming = {
            guard session.isStreaming else { return false }
            session.stop()
            return true
        }
        window.onCommandReturn = { if session.canSend { session.submit() } }
        window.center()
        if let previous = records.last?.window {
            let previousTopLeft = NSPoint(x: previous.frame.minX, y: previous.frame.maxY)
            let cascadedTopLeft = previous.cascadeTopLeft(from: previousTopLeft)
            window.setFrameTopLeftPoint(cascadedTopLeft)
        }
        delegate.attach(to: window)
        return window
    }

    private func activate(_ window: NSWindow) {
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        (window as? OpticalStudyWindow)?.focusComposerIfPresent()
    }

    func sessionForTesting(resultID: UUID) -> FollowUpSession? {
        records.first { $0.resultID == resultID }?.session
    }

    func windowForTesting(resultID: UUID) -> NSWindow? {
        records.first { $0.resultID == resultID }?.window
    }
}

@MainActor
@Observable
final class FollowUpFocusRequest {
    private(set) var generation = 0
    func request() { generation += 1 }
}

@MainActor
private final class FollowUpWindowDelegate: NSObject, NSWindowDelegate {
    private let onClose: () -> Void
    private weak var window: NSWindow?
    private var isAligningButtons = false
    private var titlebarObserver: NSObjectProtocol?

    init(onClose: @escaping () -> Void) { self.onClose = onClose }

    isolated deinit { removeTitlebarObserver() }

    func attach(to window: NSWindow) {
        removeTitlebarObserver()
        self.window = window
        if let titlebarView = window.standardWindowButton(.closeButton)?.superview {
            titlebarView.postsFrameChangedNotifications = true
            titlebarObserver = NotificationCenter.default.addObserver(
                forName: NSView.frameDidChangeNotification,
                object: titlebarView,
                queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated { self?.alignWindowButtonsIfNeeded() }
            }
        }
        alignWindowButtonsIfNeeded()
    }

    private func removeTitlebarObserver() {
        if let titlebarObserver { NotificationCenter.default.removeObserver(titlebarObserver) }
        titlebarObserver = nil
    }

    nonisolated func windowDidResize(_ notification: Notification) {
        MainActor.assumeIsolated { alignWindowButtonsIfNeeded() }
    }

    nonisolated func windowWillClose(_ notification: Notification) {
        MainActor.assumeIsolated {
            removeTitlebarObserver()
            window = nil
            onClose()
        }
    }

    private func alignWindowButtonsIfNeeded() {
        guard !isAligningButtons, let window, window.frame.height >= DesignTokens.FollowUp.topBarHeight else { return }
        isAligningButtons = true
        defer { isAligningButtons = false }

        window.standardWindowButton(.closeButton)?.superview?.layoutSubtreeIfNeeded()
        let targetMidY = window.frame.height - DesignTokens.FollowUp.topBarHeight / 2
        for type in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] {
            guard let button = window.standardWindowButton(type), let superview = button.superview else { continue }
            let inWindow = button.convert(button.bounds, to: nil)
            let deltaY = targetMidY - inWindow.midY
            guard abs(deltaY) > 0.5 else { continue }
            let targetFrame = superview.convert(inWindow.offsetBy(dx: 0, dy: deltaY), from: nil)
            button.setFrameOrigin(NSPoint(x: button.frame.origin.x, y: targetFrame.origin.y))
        }
    }
}
