import AppKit
import Observation
import SwiftUI

@MainActor
@Observable
final class FavoritesWindowController {
    @MainActor
    private final class CloseDelegate: NSObject, NSWindowDelegate {
        let onClose: @MainActor () -> Void
        init(onClose: @escaping @MainActor () -> Void) { self.onClose = onClose }
        nonisolated func windowWillClose(_ notification: Notification) {
            MainActor.assumeIsolated { self.onClose() }
        }
    }

    let store: FavoriteStore
    let readingTextSize: () -> ReadingTextSize
    private var window: NSWindow?
    @ObservationIgnored private var closeDelegate: CloseDelegate?

    init(store: FavoriteStore, readingTextSize: @escaping () -> ReadingTextSize = { .standard }) {
        self.store = store
        self.readingTextSize = readingTextSize
    }

    func show() {
        if window == nil {
            let window = NSWindow(
                contentViewController: NSHostingController(
                    rootView: FavoritesView(store: store, readingTextSize: readingTextSize)
                )
            )
            window.title = "翻译收藏"
            window.styleMask = [.titled, .closable, .resizable]
            window.collectionBehavior = [.fullScreenAuxiliary]
            window.setContentSize(DesignTokens.Favorites.initialSize)
            window.contentMinSize = DesignTokens.Favorites.minimumSize
            window.isReleasedWhenClosed = false
            window.center()
            let delegate = CloseDelegate { [weak self] in
                guard let self else { return }
                let closing = self.window
                self.window = nil
                self.closeDelegate = nil
                closing?.delegate = nil
                closing?.contentViewController = nil
            }
            window.delegate = delegate
            self.closeDelegate = delegate
            self.window = window
        }
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }
}

struct FavoritesView: View {
    private enum DetailStateKey: Equatable {
        case selected(UUID), noSearchMatches, nothingSelected
    }

    private static let chineseLocale = Locale(identifier: "zh_CN")

    @Bindable var store: FavoriteStore
    var readingTextSize: () -> ReadingTextSize = { .standard }
    var reduceMotionOverride: Bool? = nil
    private let autoSelectFirst: Bool
    @State private var query: String
    @State private var selection: UUID?
    @State private var confirmsClear = false
    @State private var copyState = PanelScopedCopyState<UUID>(duration: .seconds(1.4))
    @State private var detailFade = ScrollEdgeFadeState()
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceMotion) private var envReduceMotion

    private var reduceMotion: Bool {
        DesignTokens.Motion.shouldReduceMotion(override: reduceMotionOverride, environment: envReduceMotion)
    }

    private func easeOut(_ duration: TimeInterval = DesignTokens.Motion.controlStateDuration) -> Animation? {
        DesignTokens.Motion.easeOut(duration, reduceMotion: reduceMotion)
    }

    init(
        store: FavoriteStore,
        initialQuery: String = "",
        initialSelection: UUID? = nil,
        autoSelectFirst: Bool = true,
        readingTextSize: @escaping () -> ReadingTextSize = { .standard },
        reduceMotionOverride: Bool? = nil
    ) {
        self.store = store
        self.autoSelectFirst = autoSelectFirst
        self.readingTextSize = readingTextSize
        self.reduceMotionOverride = reduceMotionOverride
        _query = State(initialValue: initialQuery)
        _selection = State(initialValue: initialSelection ?? (autoSelectFirst ? store.favorites.first?.id : nil))
    }

    nonisolated static func matches(_ favorite: TranslationFavorite, query: String) -> Bool {
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !needle.isEmpty else { return true }
        return (favorite.original?.localizedCaseInsensitiveContains(needle) ?? false)
            || favorite.translation.localizedCaseInsensitiveContains(needle)
    }

    nonisolated static func normalizedPreview(_ text: String) -> String {
        text.components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
    }

    private var trimmedQuery: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var isSearching: Bool { !trimmedQuery.isEmpty }
    private var results: [TranslationFavorite] {
        isSearching ? store.favorites.filter { Self.matches($0, query: trimmedQuery) } : store.favorites
    }
    private var selected: TranslationFavorite? { results.first { $0.id == selection } }

    private var detailStateKey: DetailStateKey {
        if let item = selected { .selected(item.id) }
        else if results.isEmpty { .noSearchMatches }
        else { .nothingSelected }
    }

    var body: some View {
        VStack(spacing: 0) {
            if store.favorites.isEmpty {
                emptyDetail(
                    symbol: "star",
                    title: "留住值得再读的译文",
                    subtitle: "在划词译文面板或输入翻译胶囊中点击收藏，之后在这里找回。"
                )
            } else {
                HSplitView {
                    sidebar.frame(
                        minWidth: DesignTokens.Favorites.sidebarMinimum,
                        idealWidth: DesignTokens.Favorites.sidebarIdeal,
                        maxWidth: DesignTokens.Favorites.sidebarMaximum
                    )
                    detail.frame(
                        minWidth: DesignTokens.Favorites.detailMinimum,
                        maxWidth: .infinity,
                        maxHeight: .infinity
                    )
                }
            }

            animatedFooterBanner(for: store.errorMessage) { error in
                Label(error, systemImage: "exclamationmark.triangle")
                    .font(.system(size: DesignTokens.Typography.bodyControl))
                    .foregroundStyle(DesignTokens.Status.warning)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 24)
                    .padding(.vertical, 12)
            }

            animatedFooterBanner(for: store.recentlyDeleted?.id) { deletedID in
                HStack(spacing: 12) {
                    Label("已删除一条收藏", systemImage: "trash")
                        .font(.system(size: DesignTokens.Typography.bodyControl))
                        .foregroundStyle(DesignTokens.textPrimary)
                    PanelRoleButton(title: "撤销", role: .secondary) {
                        store.undoDelete()
                        if store.contains(deletedID) { selection = deletedID }
                    }
                    Spacer()
                    PanelRoleButton(role: .icon) { store.dismissUndo() } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: DesignTokens.Typography.bodyMeta, weight: .medium))
                            .frame(width: DesignTokens.Panel.controlHeight, height: DesignTokens.Panel.controlHeight)
                    }
                    .help("关闭提示，放弃本次撤销")
                    .accessibilityLabel("关闭撤销提示")
                }
                .padding(.horizontal, 24)
                .padding(.vertical, 10)
                .background(DesignTokens.Settings.sidebarBackground)
            }
        }
        .background(DesignTokens.Chrome.background)
        .tint(DesignTokens.Brand.controlTint)
        .environment(\.glanceReduceMotionOverride, reduceMotionOverride)
        .onAppear {
            if autoSelectFirst, selection == nil, !isSearching { selection = store.favorites.first?.id }
        }
        .onChange(of: query) { _, _ in
            if selected == nil { selection = nil }
            copyState.clear()
        }
        .onChange(of: selection) { _, _ in
            copyState.clear()
            detailFade = ScrollEdgeFadeState()
        }
        .onDisappear { copyState.clear() }
        .onChange(of: store.revision) { _, _ in
            if let selection, !store.contains(selection) { self.selection = nil }
        }
        .confirmationDialog("确定清空全部收藏？", isPresented: $confirmsClear, titleVisibility: .visible) {
            Button("清空全部", role: .destructive) { store.clearAll(); selection = nil }
            Button("取消", role: .cancel) {}
        } message: { Text("此操作不可撤销") }
    }

    private func animatedFooterBanner<Value: Equatable, Content: View>(
        for item: Value?,
        @ViewBuilder content: (Value) -> Content
    ) -> some View {
        VStack(spacing: 0) {
            if let item {
                OpticalDivider()
                content(item)
                    .transition(reduceMotion ? .identity : .opacity.combined(with: .move(edge: .bottom)))
            }
        }
        .clipped()
        .animation(
            easeOut(item != nil ? DesignTokens.Motion.panelAppearDuration : DesignTokens.Motion.panelDismissDuration),
            value: item
        )
    }

    private var sidebar: some View {
        let visibleResults = results
        let hoverAnimation = easeOut(DesignTokens.Motion.controlHoverDuration)
        return VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: DesignTokens.Spacing.small) {
                Text(isSearching ? "找到 \(visibleResults.count) 条收藏" : "\(store.favorites.count) 条收藏")
                    .font(DesignTokens.Typography.monoMetaFont(weight: .medium))
                    .foregroundStyle(DesignTokens.textSecondary)
                    .contentTransition(reduceMotion ? .identity : .opacity)
                    .animation(easeOut(), value: isSearching)
                SettingsSearchField("搜索原文或译文", text: $query)
                    .accessibilityLabel("搜索收藏")
            }
            .padding(.top, 14)
            .padding(.horizontal, 14)
            .padding(.bottom, 10)
            OpticalDivider()
            ScrollViewReader { proxy in
                List {
                    ForEach(Array(visibleResults.enumerated()), id: \.element.id) { index, item in
                        let nextSelected = visibleResults.indices.contains(index + 1)
                            && selection == visibleResults[index + 1].id
                        favoriteRow(
                            item,
                            showsDivider: index < visibleResults.count - 1 && selection != item.id && !nextSelected,
                            hoverAnimation: hoverAnimation
                        )
                        .id(item.id)
                        .listRowInsets(EdgeInsets(top: 1, leading: 10, bottom: 1, trailing: 10))
                        .listRowSeparator(.hidden)
                        .listRowBackground(Color.clear)
                    }
                }
                .listStyle(.plain)
                .scrollContentBackground(.hidden)
                .contentMargins(.vertical, 6, for: .scrollContent)
                .accessibilityLabel("翻译收藏列表")
                .onMoveCommand { moveSelection($0, in: visibleResults) }
                .onChange(of: selection) { _, id in
                    if let id { withAnimation(easeOut()) { proxy.scrollTo(id) } }
                }
            }
            OpticalDivider()
            HStack {
                PanelRoleButton(title: "清空全部…", role: .destructiveText) { confirmsClear = true }
                    .disabled(store.favorites.isEmpty)
                Spacer()
            }
            .padding(.horizontal, 14)
            .frame(height: 48)
        }
        .background(DesignTokens.Settings.sidebarBackground)
    }

    private func favoriteRow(
        _ item: TranslationFavorite,
        showsDivider: Bool,
        hoverAnimation: Animation?
    ) -> some View {
        FavoriteRowButton(
            preview: Self.normalizedPreview(PanelMarkdown.previewText(item.translation)),
            subtitle: Self.normalizedPreview(item.original ?? (item.fromScreenshot ? "来自截图" : "无原文")),
            meta: "\(actionTitle(item)) · \(TargetLanguage(rawValue: item.targetLanguage)?.displayName ?? item.targetLanguage)",
            dateText: item.createdAt.formatted(.dateTime.month().day().locale(Self.chineseLocale)),
            isSelected: selection == item.id,
            showsDivider: showsDivider,
            hoverAnimation: hoverAnimation,
            onSelect: { selection = item.id }
        )
    }

    private func moveSelection(_ direction: MoveCommandDirection, in visibleResults: [TranslationFavorite]) {
        guard direction == .up || direction == .down, !visibleResults.isEmpty else { return }
        guard let currentID = selection,
              let index = visibleResults.firstIndex(where: { $0.id == currentID }) else {
            selection = visibleResults.first?.id
            return
        }
        let nextIndex = index + (direction == .up ? -1 : 1)
        if visibleResults.indices.contains(nextIndex) { selection = visibleResults[nextIndex].id }
    }

    private var detail: some View {
        let textSize = readingTextSize()
        let stateKey = detailStateKey
        let transition: AnyTransition = reduceMotion ? .identity : .opacity
        return ZStack {
            switch stateKey {
            case .selected:
                if let item = selected {
                    detailContent(item, textSize: textSize, transition: transition)
                        .transition(transition)
                }
            case .noSearchMatches:
                emptyDetail(symbol: "magnifyingglass", title: "没有匹配的收藏", subtitle: "换个关键词，或清除搜索查看全部。", showsClearSearch: true)
                    .transition(transition)
            case .nothingSelected:
                emptyDetail(symbol: "text.book.closed", title: "选择一条收藏", subtitle: "从左侧选择，查看完整原文与译文。")
                    .transition(transition)
            }
        }
        .background(DesignTokens.Chrome.background)
        .animation(easeOut(), value: stateKey)
    }

    private var metaDot: some View {
        Text("·")
            .font(DesignTokens.Typography.monoMetaFont())
            .foregroundStyle(DesignTokens.textTertiary)
            .accessibilityHidden(true)
    }

    private func detailContent(
        _ item: TranslationFavorite,
        textSize: ReadingTextSize,
        transition: AnyTransition
    ) -> some View {
        let translationFontSize = DesignTokens.Typography.size(DesignTokens.Typography.bodyReading, textSize: textSize)
        let originalFontSize = DesignTokens.Typography.size(DesignTokens.Typography.panelOriginal, textSize: textSize)
        let fontScale = DesignTokens.Typography.fontScale(for: textSize)
        let translationLineSpacing = DesignTokens.Typography.lineSpacing(DesignTokens.Typography.translationLineSpacing, scale: fontScale)
        let originalLineSpacing = DesignTokens.Typography.lineSpacing(DesignTokens.Typography.originalLineSpacing, scale: fontScale)
        let isCopied = copyState.isCopied(item.id)
        let defaultCopyTitle = copyActionTitle(for: item)
        let copyTitle = isCopied ? "已复制" : defaultCopyTitle
        let targetDisplay = TargetLanguage(rawValue: item.targetLanguage)?.displayName ?? item.targetLanguage
        return VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .center, spacing: DesignTokens.Spacing.small) {
                Text(actionTitle(item))
                    .font(DesignTokens.Settings.sectionTitle)
                    .foregroundStyle(DesignTokens.textPrimary)
                    .fixedSize()
                metaDot
                Text(targetDisplay).foregroundStyle(DesignTokens.textSecondary).fixedSize()
                metaDot
                Text("服务方案：\(item.providerName)")
                    .foregroundStyle(DesignTokens.textSecondary)
                    .truncationMode(.tail)
                if item.fromScreenshot {
                    Label("来自截图", systemImage: "viewfinder")
                        .foregroundStyle(DesignTokens.textSecondary)
                        .fixedSize()
                }
                Spacer(minLength: DesignTokens.Spacing.small)
                Text(item.createdAt.formatted(.dateTime.year().month().day().hour().minute().locale(Self.chineseLocale)))
                    .foregroundStyle(DesignTokens.textTertiary)
                    .fixedSize()
            }
            .font(DesignTokens.Typography.monoMetaFont())
            .lineLimit(1)
            .padding(.horizontal, 28)
            .frame(height: 44)
            OpticalDivider()
            ZStack {
                ScrollView {
                    VStack(alignment: .leading, spacing: DesignTokens.Spacing.xLarge) {
                        if let original = item.original {
                            VStack(alignment: .leading, spacing: 6) {
                                Text("原文")
                                    .font(DesignTokens.Typography.monoMetaFont(weight: .medium))
                                    .foregroundStyle(DesignTokens.textTertiary)
                                Text(original)
                                    .font(.system(size: originalFontSize))
                                    .lineSpacing(originalLineSpacing + 1)
                                    .foregroundStyle(DesignTokens.textSecondary)
                                    .textSelection(.enabled)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }
                            .padding(.vertical, 4)
                            .leadingMarginRule(width: 1.5, leadingPadding: 14, verticalInset: 2)
                        }
                        PanelMarkdownText(
                            text: item.translation,
                            fontScale: fontScale,
                            style: .standard,
                            colorScheme: colorScheme,
                            contrast: contrast
                        )
                        .equatable()
                        .font(.system(size: translationFontSize))
                        .lineSpacing(translationLineSpacing)
                        .foregroundStyle(DesignTokens.textPrimary)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .padding(.horizontal, 28)
                    .padding(.vertical, 22)
                    .frame(maxWidth: DesignTokens.Favorites.readingWidth + 56, alignment: .leading)
                    .frame(maxWidth: .infinity, alignment: .top)
                }
                .id(item.id)
                .trackScrollEdgeFade($detailFade)
                .opticalScrollEdgeFade(top: 6, bottom: 14, state: detailFade)
                .transition(transition)
            }
            OpticalDivider()
            HStack(spacing: DesignTokens.Spacing.medium) {
                CopyActionButton(
                    isCopied: isCopied,
                    title: defaultCopyTitle,
                    horizontalPadding: 12,
                    reduceMotion: reduceMotion
                ) {
                    NSPasteboard.general.clearContents()
                    if NSPasteboard.general.setString(item.translation, forType: .string) { copyState.flash(item.id) }
                }
                .accessibilityLabel(copyTitle)
                Spacer()
                PanelRoleButton(title: "删除", role: .destructiveText) {
                    if store.remove(item.id, allowsUndo: true) { selection = nil }
                }
            }
            .padding(.horizontal, 28)
            .frame(height: 48)
        }
    }

    private func emptyDetail(symbol: String, title: String, subtitle: String, showsClearSearch: Bool = false) -> some View {
        VStack(spacing: DesignTokens.Spacing.medium) {
            Image(systemName: symbol)
                .font(.system(size: 32, weight: .light))
                .foregroundStyle(DesignTokens.textSecondary)
                .accessibilityHidden(true)
            Text(title)
                .font(.system(size: DesignTokens.Typography.displayHeading, weight: .semibold))
                .foregroundStyle(DesignTokens.textPrimary)
            Text(subtitle)
                .font(.system(size: DesignTokens.Typography.bodyControl))
                .foregroundStyle(DesignTokens.textSecondary)
                .multilineTextAlignment(.center)
            if showsClearSearch {
                PanelRoleButton(title: "清除搜索", role: .secondary) { query = "" }
            }
        }
        .padding(32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func actionTitle(_ item: TranslationFavorite) -> String {
        switch item.actionName {
        case "译", nil: "翻译"
        case "释": "通俗解释"
        case let name?: name
        }
    }

    private func copyActionTitle(for item: TranslationFavorite) -> String {
        switch item.actionName {
        case "译", nil: "复制译文"
        default: "复制结果"
        }
    }
}

private struct FavoriteRowButton: View {
    let preview: String
    let subtitle: String
    let meta: String
    let dateText: String
    let isSelected: Bool
    let showsDivider: Bool
    let hoverAnimation: Animation?
    let onSelect: () -> Void

    @State private var isHovered = false

    var body: some View {
        VStack(spacing: 0) {
            Button(action: onSelect) {
                FavoriteRowView(
                    preview: preview,
                    subtitle: subtitle,
                    meta: meta,
                    dateText: dateText,
                    isSelected: isSelected
                )
                .equatable()
                .padding(.horizontal, 10)
                .padding(.vertical, 9)
                .selectableListRow(isSelected: isSelected, isHovered: isHovered, cornerRadius: 8)
                .animation(hoverAnimation, value: isSelected)
                .animation(hoverAnimation, value: isHovered)
            }
            .buttonStyle(.plain)
            .onHover { isHovered = $0 }
            .accessibilityAddTraits(isSelected ? .isSelected : [])

            if showsDivider {
                OpticalDivider()
                    .opacity(0.6)
                    .padding(.horizontal, 10)
                    .padding(.top, 2)
            }
        }
    }
}

private struct FavoriteRowView: View, Equatable {
    let preview: String
    let subtitle: String
    let meta: String
    let dateText: String
    let isSelected: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(preview)
                .font(.system(size: DesignTokens.Typography.bodyControl, weight: isSelected ? .semibold : .medium))
                .foregroundStyle(isSelected ? DesignTokens.Brand.accentInk : DesignTokens.textPrimary)
                .lineLimit(2)
            Text(subtitle)
                .font(.system(size: DesignTokens.Typography.bodyMeta))
                .foregroundStyle(DesignTokens.textSecondary)
                .lineLimit(1)
            HStack(spacing: DesignTokens.Spacing.small) {
                Text(meta).lineLimit(1)
                Spacer(minLength: 4)
                Text(dateText)
            }
            .font(DesignTokens.Typography.monoMetaFont())
            .foregroundStyle(DesignTokens.textTertiary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
