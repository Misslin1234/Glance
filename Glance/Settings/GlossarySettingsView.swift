import SwiftUI

struct GlossarySettingsView: View {
    private enum Column {
        static let arrowWidth: CGFloat = 18
        static let targetWidth: CGFloat = 124
        static let deleteWidth: CGFloat = 28
        static let fieldTextInset: CGFloat = 6
    }

    private enum EditingField: Hashable {
        case source(UUID), translation(UUID)
    }

    @Environment(SettingsStore.self) private var store
    @Binding var glossaryQuery: String
    @Binding var conflictContextIDs: Set<UUID>?
    let onRequestDelete: (UUID, String) -> Void

    @State private var glossaryAwaitingFocus: UUID?
    @FocusState private var editingField: EditingField?

    private static let targetOptions: [(GlossaryTarget?, String)] = TargetLanguage.allCases.map {
        (Optional(GlossaryTarget.language($0)), $0.displayName)
    } + [(Optional(GlossaryTarget.allLanguages), "所有目标语言")]

    var body: some View {
        let entries = store.glossary
        let conflictingIDs = GlossaryEntry.conflictingIDs(in: entries)
        let visible = visibleGlossary(in: entries)
        let sectionTitle = conflictContextIDs != nil
            ? "相关条目（\(visible.count) 条）"
            : glossaryQuery.isEmpty
                ? "术语表（\(entries.count) 条）"
                : "显示 \(visible.count) 条 / 共 \(entries.count) 条"

        SettingsPage(title: "术语表", subtitle: "让常用术语采用指定译法，编辑自动保存") {
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: DesignTokens.Spacing.medium) {
                    SettingsSearchField("搜索原文或指定译文", text: $glossaryQuery)
                        .frame(maxWidth: 360)
                    Spacer(minLength: 12)
                    PanelRoleButton(title: "添加术语", systemImage: "plus", role: .primary) {
                        glossaryQuery = ""
                        conflictContextIDs = nil
                        store.addGlossaryEntry()
                        if let id = store.glossary.last?.id { glossaryAwaitingFocus = id }
                    }
                }

                SettingsCardSection(
                    sectionTitle,
                    footer: "选择译法适用的目标语言。若要保留原样，两侧填相同文字并选「所有目标语言」。代码与自定义动作不使用术语表。"
                ) {
                    if conflictContextIDs != nil {
                        HStack {
                            Text("正在查看相关冲突条目")
                                .font(.system(size: DesignTokens.Typography.bodyControl, weight: .medium))
                                .foregroundStyle(DesignTokens.textPrimary)
                            Spacer()
                            PanelRoleButton(title: "返回搜索结果", role: .secondary) {
                                conflictContextIDs = nil
                                editingField = nil
                            }
                        }
                        .settingsCardRow()
                        OpticalDivider()
                    }

                    if !visible.isEmpty {
                        HStack(spacing: DesignTokens.Spacing.small) {
                            Text("原文")
                                .padding(.leading, Column.fieldTextInset)
                                .frame(maxWidth: .infinity, alignment: .leading)
                            Color.clear.frame(width: Column.arrowWidth, height: 1)
                            Text("指定译文")
                                .padding(.leading, Column.fieldTextInset)
                                .frame(maxWidth: .infinity, alignment: .leading)
                            Text("适用语言")
                                .padding(.leading, Column.fieldTextInset)
                                .frame(width: Column.targetWidth, alignment: .leading)
                            Color.clear.frame(width: Column.deleteWidth, height: 1)
                        }
                        .font(DesignTokens.Typography.monoMetaFont(weight: .medium))
                        .foregroundStyle(DesignTokens.textTertiary)
                        .padding(.top, 8)
                        .padding(.bottom, 6)
                        .accessibilityHidden(true)
                        OpticalDivider()
                    }

                    ForEach(Array(visible.enumerated()), id: \.element.id) { index, entry in
                        if index > 0 { OpticalDivider() }
                        let entryBinding = glossaryBinding(for: entry)
                        VStack(alignment: .leading, spacing: DesignTokens.Spacing.tight) {
                            HStack(alignment: .center, spacing: DesignTokens.Spacing.small) {
                                TextField("原文", text: entryBinding.source)
                                    .frame(maxWidth: .infinity)
                                    .accessibilityLabel("术语原文")
                                    .focused($editingField, equals: .source(entry.id))
                                Image(systemName: "arrow.right")
                                    .font(.system(size: DesignTokens.Typography.monoMeta))
                                    .frame(width: Column.arrowWidth)
                                    .foregroundStyle(DesignTokens.textTertiary)
                                    .accessibilityHidden(true)
                                TextField("指定译文", text: entryBinding.translation)
                                    .frame(maxWidth: .infinity)
                                    .accessibilityLabel("术语指定译文")
                                    .focused($editingField, equals: .translation(entry.id))
                                SettingsDropdown(
                                    "适用语言",
                                    selection: entryBinding.target,
                                    options: Self.targetOptions,
                                    controlSize: .small
                                )
                                .fixedSize()
                                .frame(width: Column.targetWidth, alignment: .leading)
                                Button {
                                    onRequestDelete(entry.id, entry.source)
                                } label: {
                                    Image(systemName: "trash")
                                        .font(.system(size: DesignTokens.Typography.bodyMeta))
                                        .foregroundStyle(DesignTokens.textTertiary)
                                }
                                .buttonStyle(.borderless)
                                .frame(width: Column.deleteWidth, height: Column.deleteWidth)
                                .help("删除该条")
                                .accessibilityLabel("删除术语")
                            }
                            .textFieldStyle(.roundedBorder)
                            .labelsHidden()
                            .multilineTextAlignment(.leading)
                            if entry.hasInvalidAllLanguagesTarget {
                                SettingsWarningLabel("「所有目标语言」仅用于两侧相同的词，暂不生效。")
                            } else if conflictingIDs.contains(entry.id) {
                                HStack(spacing: DesignTokens.Spacing.small) {
                                    SettingsWarningLabel("同一原文与目标语言有不同译法。请统一译文，或选择不同语言。")
                                    Spacer(minLength: 4)
                                    Button("查看冲突") {
                                        conflictContextIDs = Set(store.glossary.filter { $0.key == entry.key }.map(\.id))
                                    }
                                    .buttonStyle(.borderless)
                                    .font(.system(size: DesignTokens.Typography.bodyMeta, weight: .medium))
                                    .foregroundStyle(DesignTokens.Brand.accentInk)
                                }
                            } else if !entry.isConfigured {
                                Text("补全原文与指定译文后生效。")
                                    .font(.system(size: DesignTokens.Typography.bodyMeta))
                                    .foregroundStyle(DesignTokens.textTertiary)
                            }
                        }
                        .settingsCardRow()
                    }

                    if entries.isEmpty {
                        Label("添加术语，约定它在译文中的写法。", systemImage: "book.closed")
                            .font(.system(size: DesignTokens.Typography.bodyControl))
                            .foregroundStyle(DesignTokens.textSecondary)
                            .settingsCardRow()
                    } else if visible.isEmpty {
                        HStack {
                            Text("没有匹配的术语")
                                .font(.system(size: DesignTokens.Typography.bodyControl))
                                .foregroundStyle(DesignTokens.textSecondary)
                            Spacer()
                            PanelRoleButton(title: "清除搜索", role: .secondary) { glossaryQuery = "" }
                        }
                        .settingsCardRow()
                    }
                }
            }
            .onChange(of: glossaryQuery) { _, _ in conflictContextIDs = nil }
            .task(id: glossaryAwaitingFocus) {
                guard let id = glossaryAwaitingFocus else { return }
                await Task.yield()
                editingField = .source(id)
                glossaryAwaitingFocus = nil
            }
        }
    }

    private func visibleGlossary(in entries: [GlossaryEntry]) -> [GlossaryEntry] {
        if let conflictContextIDs { return entries.filter { conflictContextIDs.contains($0.id) } }
        let needle = glossaryQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !needle.isEmpty else { return entries }
        return entries.filter {
            $0.id == editedGlossaryID || $0.source.localizedCaseInsensitiveContains(needle)
                || $0.translation.localizedCaseInsensitiveContains(needle)
        }
    }

    private var editedGlossaryID: UUID? {
        switch editingField {
        case .source(let id), .translation(let id): id
        case nil: nil
        }
    }

    private func glossaryBinding(for entry: GlossaryEntry) -> Binding<GlossaryEntry> {
        Binding(
            get: { store.glossary.first(where: { $0.id == entry.id }) ?? entry },
            set: { updated in
                guard let index = store.glossary.firstIndex(where: { $0.id == entry.id }) else { return }
                store.glossary[index] = updated
            }
        )
    }
}
