import SwiftUI

struct CustomActionsSettingsView: View {
    @Environment(SettingsStore.self) private var store
    @Environment(\.accessibilityReduceMotion) private var envReduceMotion
    @Environment(\.glanceReduceMotionOverride) private var reduceMotionOverride
    @Binding var expandedActions: Set<UUID>
    let onRequestDelete: (UUID, String) -> Void

    @State private var actionAwaitingFocus: UUID?
    @FocusState private var focusedActionID: UUID?

    private var reduceMotion: Bool {
        DesignTokens.Motion.shouldReduceMotion(override: reduceMotionOverride, environment: envReduceMotion)
    }

    var body: some View {
        SettingsPage(title: "自定义动作", subtitle: "名称与提示词填写完整后显示在提示条中，编辑自动保存") {
            VStack(alignment: .leading, spacing: DesignTokens.Settings.sectionSpacing) {
                SettingsCardSection("内置动作") {
                    builtInRow("翻译", description: "按翻译方向输出译文")
                    OpticalDivider()
                    builtInRow("通俗解释", description: "解释术语、代码与报错")
                }

                SettingsCardSection(
                    "自定义动作（\(store.customActions.count) / \(SettingsStore.customActionLimit)）",
                    footer: "最多添加三个动作，填写完整后显示在提示条中。所需输出语言请写在提示词里；自定义动作不使用翻译方向与术语表。"
                ) {
                    ForEach(Array(store.customActions.enumerated()), id: \.element.id) { index, entry in
                        if index > 0 { OpticalDivider() }
                        let entryBinding = customActionBinding(for: entry)
                        DisclosureGroup(isExpanded: Binding(
                            get: { expandedActions.contains(entry.id) },
                            set: { if $0 { expandedActions.insert(entry.id) } else { expandedActions.remove(entry.id) } }
                        )) {
                            VStack(alignment: .leading, spacing: 10) {
                                HStack(alignment: .bottom, spacing: DesignTokens.Spacing.small) {
                                    VStack(alignment: .leading, spacing: 6) {
                                        Text("动作名称")
                                            .font(.system(size: DesignTokens.Typography.bodyMeta, weight: .medium))
                                            .foregroundStyle(DesignTokens.textSecondary)
                                        TextField("例如：总结", text: entryBinding.name)
                                            .textFieldStyle(.roundedBorder)
                                            .labelsHidden()
                                            .multilineTextAlignment(.leading)
                                            .accessibilityLabel("动作名称")
                                            .focused($focusedActionID, equals: entry.id)
                                    }
                                    Button {
                                        onRequestDelete(entry.id, entry.name)
                                    } label: {
                                        Image(systemName: "trash")
                                            .font(.system(size: DesignTokens.Typography.bodyMeta))
                                            .foregroundStyle(DesignTokens.textSecondary)
                                    }
                                    .buttonStyle(.borderless)
                                    .frame(width: 28, height: 28)
                                    .help("删除该动作")
                                    .accessibilityLabel("删除动作")
                                }
                                Text("提示词")
                                    .font(.system(size: DesignTokens.Typography.bodyMeta, weight: .medium))
                                    .foregroundStyle(DesignTokens.textSecondary)
                                ZStack(alignment: .topLeading) {
                                    TextEditor(text: entryBinding.prompt)
                                        .font(.system(size: DesignTokens.Typography.bodyControl))
                                        .frame(minHeight: 88)
                                        .scrollContentBackground(.hidden)
                                        .padding(8)
                                        .settingsCard(background: DesignTokens.Panel.codeBackground, radius: 8)
                                        .accessibilityLabel("提示词")
                                    if entry.prompt.isEmpty {
                                        Text("例如：用三句话总结要点，保留关键数字。")
                                            .font(.system(size: DesignTokens.Typography.bodyControl))
                                            .foregroundStyle(DesignTokens.textTertiary)
                                            .padding(.horizontal, 12)
                                            .padding(.vertical, 16)
                                            .allowsHitTesting(false)
                                            .accessibilityHidden(true)
                                    }
                                }
                            }
                            .padding(.top, 10)
                        } label: {
                            HStack {
                                Text(entry.name.isEmpty ? "新动作" : entry.name)
                                    .font(DesignTokens.Settings.fieldLabel)
                                    .foregroundStyle(DesignTokens.textPrimary)
                                    .lineLimit(1)
                                Spacer()
                                Text(entry.isConfigured ? "可用" : "待填写")
                                    .font(DesignTokens.Typography.monoMetaFont(weight: .medium))
                                    .foregroundStyle(DesignTokens.textTertiary)
                            }
                        }
                        .settingsCardRow()
                        .transaction { if reduceMotion { $0.animation = nil } }
                    }

                    if store.customActions.isEmpty {
                        Label("添加动作，用自己的提示词处理选中文字。", systemImage: "text.badge.plus")
                            .font(.system(size: DesignTokens.Typography.bodyControl))
                            .foregroundStyle(DesignTokens.textSecondary)
                            .padding(.top, 10)
                            .padding(.bottom, 2)
                    } else {
                        OpticalDivider()
                    }

                    HStack {
                        PanelRoleButton(title: "添加动作", systemImage: "plus", role: .primary) {
                            store.addCustomAction()
                            if let id = store.customActions.last?.id {
                                expandedActions.insert(id)
                                actionAwaitingFocus = id
                            }
                        }
                        .disabled(store.customActions.count >= SettingsStore.customActionLimit)

                        Spacer()
                        if store.customActions.count >= SettingsStore.customActionLimit {
                            Text("自定义动作最多 \(SettingsStore.customActionLimit) 个")
                                .font(DesignTokens.Typography.monoMetaFont())
                                .foregroundStyle(DesignTokens.textTertiary)
                        }
                    }
                    .padding(.vertical, 10)
                }
            }
            .onAppear {
                expandedActions.formUnion(store.customActions.filter { !$0.isConfigured }.map(\.id))
            }
            .task(id: actionAwaitingFocus) {
                guard let id = actionAwaitingFocus else { return }
                await Task.yield()
                focusedActionID = id
                actionAwaitingFocus = nil
            }
        }
    }

    private func builtInRow(_ title: String, description: String) -> some View {
        SettingsLabeledRow(title) {
            Text(description)
                .font(.system(size: DesignTokens.Typography.bodyMeta))
                .foregroundStyle(DesignTokens.textSecondary)
        }
        .settingsCardRow()
    }

    private func customActionBinding(for entry: CustomActionConfig) -> Binding<CustomActionConfig> {
        Binding(
            get: { store.customActions.first(where: { $0.id == entry.id }) ?? entry },
            set: { updated in
                guard store.customActions.first(where: { $0.id == entry.id }) != updated else { return }
                store.updateCustomAction(updated)
            }
        )
    }
}
