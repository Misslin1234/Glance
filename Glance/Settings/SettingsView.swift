import AppKit
import SwiftUI

enum SettingsSection: String, CaseIterable, Identifiable {
    case general = "通用"
    case shortcuts = "快捷键"
    case translation = "翻译"
    case services = "翻译服务"
    case actions = "自定义动作"
    case glossary = "术语表"
    var id: Self { self }

    var iconName: String {
        switch self {
        case .general: "slider.horizontal.3"
        case .shortcuts: "command"
        case .translation: "character.bubble"
        case .services: "server.rack"
        case .actions: "text.badge.plus"
        case .glossary: "book.closed"
        }
    }
}

struct SettingsView: View {
    @Environment(SettingsStore.self) private var store
    @Environment(LoginItemCoordinator.self) private var loginItem
    @Environment(PermissionCoordinator.self) private var permission
    @Environment(FavoritesWindowController.self) private var favoritesWindow
    @Environment(\.accessibilityReduceMotion) private var envReduceMotion
    @Environment(\.glanceReduceMotionOverride) private var reduceMotionOverride
    @Bindable var session: SettingsSession
    @State private var dictionaryCoordinator: LocalDictionaryCoordinator
    @FocusState private var focusedSection: SettingsSection?
    private let availabilityStore: SystemTranslationAvailabilityStore
    private var reduceMotion: Bool {
        DesignTokens.Motion.shouldReduceMotion(override: reduceMotionOverride, environment: envReduceMotion)
    }
    @State private var confirmsClearingFavorites = false
    @State private var expandedActions: Set<UUID> = []
    @State private var glossaryQuery = ""
    @State private var conflictContextIDs: Set<UUID>?
    @State private var deletion: Deletion?

    private enum Deletion {
        case action(id: UUID, title: String)
        case term(id: UUID, title: String)

        var alertTitle: String {
            let (kind, emptyLabel, raw) = switch self {
            case .action(_, let title): ("动作", "删除未命名动作？", title)
            case .term(_, let title): ("术语", "删除这条术语？", title)
            }
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? emptyLabel : "删除\(kind)「\(trimmed)」？"
        }
    }

    init(
        session: SettingsSession,
        dictionaryCoordinator: LocalDictionaryCoordinator = .shared,
        availabilityStore: SystemTranslationAvailabilityStore = SystemTranslationAvailabilityStore(port: SystemTranslationEngine.disabled)
    ) {
        self.session = session
        _dictionaryCoordinator = State(initialValue: dictionaryCoordinator)
        self.availabilityStore = availabilityStore
    }

    var body: some View {
        HStack(spacing: 0) {
            SettingsNavigationRail(selection: $session.selectedSection, focusedSection: $focusedSection, reduceMotion: reduceMotion)
            OpticalDivider(axis: .vertical)
            content.frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .tint(DesignTokens.Brand.controlTint)
        .frame(minWidth: DesignTokens.Settings.minimumWidth, minHeight: DesignTokens.Settings.minimumHeight)
        .background(DesignTokens.Settings.background)
        .onDisappear { session.stopProviderTest() }
        .background(
            SettingsWindowLifecycleObserver(
                permission: permission,
                onOpen: {
                    dictionaryCoordinator.refresh()
                    loginItem.refresh()
                    permission.refresh()
                },
                onClose: { session.stopProviderTest() },
                configuresSettingsWindow: true
            )
        )
        .confirmationDialog("确定清空全部收藏？", isPresented: $confirmsClearingFavorites, titleVisibility: .visible) {
            Button("清空全部", role: .destructive) { favoritesWindow.store.clearAll() }
            Button("取消", role: .cancel) {}
        } message: {
            Text("清空后无法恢复。")
        }
        .alert(
            deletion?.alertTitle ?? "",
            isPresented: Binding(get: { deletion != nil }, set: { if !$0 { deletion = nil } }),
            presenting: deletion
        ) { item in
            Button("删除", role: .destructive) {
                switch item {
                case .action(let id, _): store.removeCustomAction(id)
                case .term(let id, _): store.removeGlossaryEntry(id)
                }
                deletion = nil
            }
            Button("取消", role: .cancel) { deletion = nil }
        } message: { _ in
            Text("删除后无法恢复。")
        }
    }

    private var content: some View {
        ZStack {
            Group {
                switch session.selectedSection {
                case .general:
                    GeneralSettingsView(onRequestClearFavorites: { confirmsClearingFavorites = true })
                case .shortcuts:
                    ShortcutsSettingsView(onOpenPermissions: { session.selectedSection = .general })
                case .translation:
                    TranslationSettingsView(dictionaryCoordinator: dictionaryCoordinator, availabilityStore: availabilityStore)
                case .services:
                    ProviderSettingsView(editor: session.providerEditor)
                case .actions:
                    CustomActionsSettingsView(
                        expandedActions: $expandedActions,
                        onRequestDelete: { id, title in deletion = .action(id: id, title: title) }
                    )
                case .glossary:
                    GlossarySettingsView(
                        glossaryQuery: $glossaryQuery,
                        conflictContextIDs: $conflictContextIDs,
                        onRequestDelete: { id, title in deletion = .term(id: id, title: title) }
                    )
                }
            }
            .id(session.selectedSection)
            .transition(reduceMotion ? .identity : .opacity)
        }
        .animation(
            DesignTokens.Motion.easeOut(DesignTokens.Motion.controlStateDuration, reduceMotion: reduceMotion),
            value: session.selectedSection
        )
    }
}

struct SettingsWindowLifecycleObserver: NSViewRepresentable {
    var permission: PermissionCoordinator? = nil
    var onOpen: (() -> Void)? = nil
    let onClose: () -> Void
    var configuresSettingsWindow = false

    func makeNSView(context: Context) -> LifecycleObserverView {
        let view = LifecycleObserverView()
        configure(view)
        return view
    }

    func updateNSView(_ nsView: LifecycleObserverView, context: Context) {
        configure(nsView)
    }

    private func configure(_ view: LifecycleObserverView) {
        view.bindPermission(permission)
        view.onOpen = onOpen
        view.onClose = onClose
        view.configuresSettingsWindow = configuresSettingsWindow
    }

    final class LifecycleObserverView: NSView {
        private enum State { case detached, awaitingFirstKey, key, inactive }

        var onOpen: (() -> Void)?
        var onClose: (() -> Void)?
        var configuresSettingsWindow = false
        private var state: State = .detached
        private let surfaceLease = PermissionSurfaceLease()

        func bindPermission(_ permission: PermissionCoordinator?) {
            surfaceLease.attach(to: permission)
            if state != .detached { surfaceLease.beginIfNeeded() }
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            NotificationCenter.default.removeObserver(self)
            guard let window else {
                state = .detached
                surfaceLease.end()
                return
            }
            if configuresSettingsWindow {
                window.title = "Glance 设置"
                window.titleVisibility = .hidden
                window.titlebarAppearsTransparent = true
                window.titlebarSeparatorStyle = .line
                window.backgroundColor = DesignTokens.dynamicNSColor(light: 0xF3F5FA, dark: 0x11131A)
            }
            for (name, selector) in [
                (NSWindow.willCloseNotification, #selector(windowWillClose)),
                (NSWindow.didBecomeKeyNotification, #selector(windowBecameKey)),
                (NSWindow.didResignKeyNotification, #selector(windowResignedKey)),
            ] {
                NotificationCenter.default.addObserver(self, selector: selector, name: name, object: window)
            }
            state = window.isKeyWindow ? .key : .awaitingFirstKey
            surfaceLease.beginIfNeeded()
            onOpen?()
        }

        @objc private func windowWillClose(_ notification: Notification) {
            state = .detached
            surfaceLease.end()
            onClose?()
        }

        @objc private func windowResignedKey(_ notification: Notification) {
            if state == .key || state == .awaitingFirstKey { state = .inactive }
        }

        @objc private func windowBecameKey(_ notification: Notification) {
            let shouldOpen = state == .inactive || state == .detached
            state = .key
            if shouldOpen {
                surfaceLease.beginIfNeeded()
                onOpen?()
            }
        }

        deinit { NotificationCenter.default.removeObserver(self) }
    }
}

struct SettingsPage<Content: View>: View {
    private static var centeredContainerMaxWidth: CGFloat {
        DesignTokens.Settings.contentWidth + DesignTokens.Settings.pageHorizontalPadding * 2
    }

    let title: String
    let subtitle: String
    @ViewBuilder var content: Content

    @State private var scrollFade = ScrollEdgeFadeState()
    @Environment(\.accessibilityReduceMotion) private var envReduceMotion
    @Environment(\.glanceReduceMotionOverride) private var reduceMotionOverride

    private var reduceMotion: Bool {
        DesignTokens.Motion.shouldReduceMotion(override: reduceMotionOverride, environment: envReduceMotion)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            SettingsPageHeader(title: title, subtitle: subtitle, centeredMaxWidth: Self.centeredContainerMaxWidth)
            OpticalDivider()
                .opacity(scrollFade.showTop ? 1 : 0)
                .animation(
                    DesignTokens.Motion.easeOut(DesignTokens.Motion.controlHoverDuration, reduceMotion: reduceMotion),
                    value: scrollFade.showTop
                )
            ScrollView {
                content
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, DesignTokens.Settings.pageHorizontalPadding)
                    .padding(.top, 8)
                    .padding(.bottom, 28)
                    .frame(maxWidth: Self.centeredContainerMaxWidth, alignment: .leading)
                    .frame(maxWidth: .infinity, alignment: .top)
            }
            .trackScrollEdgeFade($scrollFade)
            .scrollContentBackground(.hidden)
        }
        .font(.system(size: DesignTokens.Typography.bodyControl))
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}

struct SettingsPageHeader: View {
    let title: String
    let subtitle: String
    var horizontalPadding: CGFloat = DesignTokens.Settings.pageHorizontalPadding
    var topPadding: CGFloat = 24
    var bottomPadding: CGFloat = 16
    var centeredMaxWidth: CGFloat? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(DesignTokens.Settings.pageTitle)
                .tracking(-0.4)
                .foregroundStyle(DesignTokens.textPrimary)
            Text(subtitle)
                .font(.system(size: DesignTokens.Typography.bodyMeta))
                .foregroundStyle(DesignTokens.Settings.secondaryText)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, horizontalPadding)
        .padding(.top, topPadding)
        .padding(.bottom, bottomPadding)
        .frame(maxWidth: centeredMaxWidth ?? .infinity, alignment: .leading)
        .frame(maxWidth: .infinity, alignment: centeredMaxWidth == nil ? .leading : .center)
    }
}

struct SettingsCardSection<Content: View>: View {
    let title: String?
    let footer: String?
    @ViewBuilder let content: () -> Content

    init(_ title: String? = nil, footer: String? = nil, @ViewBuilder content: @escaping () -> Content) {
        self.title = title
        self.footer = footer
        self.content = content
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let title {
                Text(title)
                    .font(DesignTokens.Settings.sectionTitle)
                    .monospacedDigit()
                    .foregroundStyle(DesignTokens.textPrimary)
                    .padding(.leading, 2)
                    .padding(.bottom, DesignTokens.Spacing.small)
            }
            VStack(alignment: .leading, spacing: 0, content: content)
                .padding(.horizontal, DesignTokens.Settings.cardHorizontalPadding)
                .padding(.vertical, DesignTokens.Settings.cardVerticalPadding)
                .frame(maxWidth: .infinity, alignment: .leading)
                .settingsCard()
            if let footer {
                Text(footer)
                    .font(.system(size: DesignTokens.Typography.bodyMeta))
                    .foregroundStyle(DesignTokens.textTertiary)
                    .padding(.leading, 2)
                    .padding(.top, 6)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

struct SettingsLabeledRow<Trailing: View>: View {
    let title: String
    var spacing: CGFloat = DesignTokens.Spacing.medium
    @ViewBuilder let trailing: () -> Trailing

    init(_ title: String, spacing: CGFloat = DesignTokens.Spacing.medium, @ViewBuilder trailing: @escaping () -> Trailing) {
        self.title = title
        self.spacing = spacing
        self.trailing = trailing
    }

    var body: some View {
        HStack(spacing: spacing) {
            Text(title)
                .font(DesignTokens.Settings.fieldLabel)
                .foregroundStyle(DesignTokens.textPrimary)
            Spacer()
            trailing()
        }
    }
}

struct SettingsWarningLabel: View {
    let text: String
    init(_ text: String) { self.text = text }

    var body: some View {
        Label(text, systemImage: "exclamationmark.triangle.fill")
            .font(.system(size: DesignTokens.Typography.bodyMeta))
            .foregroundStyle(DesignTokens.Status.warning)
    }
}

extension View {
    func settingsCardRow() -> some View {
        self
            .padding(.vertical, DesignTokens.Settings.rowVerticalPadding)
            .frame(maxWidth: .infinity, minHeight: DesignTokens.Settings.rowMinHeight, alignment: .leading)
    }
}
