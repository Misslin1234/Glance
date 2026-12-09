import AppKit
import SwiftUI

struct ProviderSettingsView: View {
    static let footerHeight: CGFloat = 52

    @Bindable var editor: ProviderEditorState
    var reduceMotionOverride: Bool? = nil
    @State private var confirmsDeletion = false
    @State private var helpExpanded = false
    @State private var hoveredProviderID: UUID?
    @FocusState private var focusedProvider: UUID?
    @Namespace private var providerSelectionNamespace
    @Environment(\.accessibilityReduceMotion) private var envReduceMotion

    private var reduceMotion: Bool {
        DesignTokens.Motion.shouldReduceMotion(override: reduceMotionOverride, environment: envReduceMotion)
    }

    private var draft: Binding<ProviderProfileDraft> {
        Binding(get: { editor.selectedDraft }, set: { editor.edit($0) })
    }

    private var deletionAlertTitle: String {
        let name = editor.selectedDraft.trimmedName
        return name.isEmpty ? "删除未命名方案？" : "删除方案「\(name)」？"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            SettingsPageHeader(
                title: "翻译服务",
                subtitle: "保存连接配置，再选择日常使用的方案",
                horizontalPadding: 24,
                topPadding: 22,
                bottomPadding: 14
            )
            OpticalDivider()
            HStack(spacing: 0) {
                providerList
                OpticalDivider(axis: .vertical)
                details
            }
        }
        .environment(\.glanceReduceMotionOverride, reduceMotionOverride)
        .alert(deletionAlertTitle, isPresented: $confirmsDeletion) {
            Button("删除方案", role: .destructive) { editor.deleteSelected() }
            Button("取消", role: .cancel) {}
        } message: {
            Text("该方案的已保存配置和密钥将被删除。")
        }
    }

    private var providerList: some View {
        let hoverAnimation = DesignTokens.Motion.easeOut(
            DesignTokens.Motion.controlHoverDuration,
            reduceMotion: reduceMotion
        )
        return VStack(spacing: 0) {
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(spacing: 3) {
                        ForEach(editor.rows) { item in
                            let isSelected = editor.selectedID == item.id
                            let isHovered = hoveredProviderID == item.id
                            Button {
                                editor.select(item.id)
                                focusedProvider = item.id
                            } label: {
                                VStack(alignment: .leading, spacing: 4) {
                                    HStack(spacing: 8) {
                                        Text(item.name.isEmpty ? "未命名方案" : item.name)
                                            .font(.system(
                                                size: DesignTokens.Typography.bodyControl,
                                                weight: isSelected ? .semibold : .medium
                                            ))
                                            .lineLimit(1)
                                            .foregroundStyle(isSelected ? DesignTokens.Brand.accentInk : DesignTokens.textPrimary)
                                        Spacer(minLength: 4)
                                        if item.id == editor.store.defaultProviderProfileID {
                                            Text("默认")
                                                .font(DesignTokens.Typography.monoMetaFont(weight: .medium))
                                                .foregroundStyle(DesignTokens.textTertiary)
                                                .accessibilityLabel("默认方案")
                                        }
                                    }
                                    HStack(spacing: 8) {
                                        Text(item.apiProtocol.displayName).lineLimit(1)
                                        Spacer(minLength: 4)
                                        if editor.isDirty(item.id) {
                                            Text("未保存").foregroundStyle(DesignTokens.Status.warning)
                                        }
                                    }
                                    .font(DesignTokens.Typography.monoMetaFont())
                                    .foregroundStyle(DesignTokens.textTertiary)
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(DesignTokens.Settings.providerRowPadding)
                                .selectableListRow(
                                    isSelected: isSelected,
                                    isHovered: isHovered,
                                    namespace: providerSelectionNamespace,
                                    selectionID: "selectedProviderFill"
                                )
                            }
                            .buttonStyle(.plain)
                            .onHover { hovering in
                                if hovering {
                                    hoveredProviderID = item.id
                                } else if hoveredProviderID == item.id {
                                    hoveredProviderID = nil
                                }
                            }
                            .focused($focusedProvider, equals: item.id)
                            .accessibilityAddTraits(isSelected ? .isSelected : [])
                            .id(item.id)
                        }
                    }
                    .animation(hoverAnimation, value: editor.selectedID)
                    .animation(hoverAnimation, value: hoveredProviderID)
                    .padding(10)
                }
                .accessibilityLabel("服务方案")
                .onDisappear { hoveredProviderID = nil }
                .onMoveCommand { direction in
                    guard let index = editor.rows.firstIndex(where: { $0.id == focusedProvider }),
                          direction == .up || direction == .down else { return }
                    let next = index + (direction == .up ? -1 : 1)
                    guard editor.rows.indices.contains(next) else { return }
                    let id = editor.rows[next].id
                    editor.select(id)
                    focusedProvider = id
                }
                .onChange(of: editor.selectedID) { _, id in
                    withAnimation(hoverAnimation) { proxy.scrollTo(id) }
                }
            }
            OpticalDivider()
            HStack(spacing: 8) {
                Button("添加", systemImage: "plus") { editor.add() }
                    .font(.system(size: DesignTokens.Typography.bodyMeta, weight: .medium))
                    .foregroundStyle(DesignTokens.textSecondary)
                    .help("添加方案，沿用当前已保存的连接配置")
                    .accessibilityLabel("添加方案")
                Spacer(minLength: 0)
                Button {
                    if editor.isNew { editor.restore() } else { confirmsDeletion = true }
                } label: {
                    Image(systemName: "trash")
                        .font(.system(size: DesignTokens.Typography.bodyMeta))
                        .foregroundStyle(DesignTokens.textTertiary)
                }
                .disabled(!editor.canDelete)
                .help(editor.canDelete ? "删除选中的方案" : "默认方案不能删除，请先将其他方案设为默认")
                .accessibilityLabel("删除方案")
            }
            .buttonStyle(.borderless)
            .padding(.horizontal, 14)
            .frame(height: Self.footerHeight)
        }
        .frame(width: DesignTokens.Settings.providerListWidth)
        .background(DesignTokens.Settings.sidebarBackground)
    }

    private var details: some View {
        VStack(alignment: .leading, spacing: 0) {
            ScrollView {
                configuration
                    .padding(.horizontal, 24)
                    .padding(.vertical, 18)
                    .frame(maxWidth: 660, alignment: .leading)
                    .frame(maxWidth: .infinity, alignment: .topLeading)
            }
            .scrollContentBackground(.hidden)
            OpticalDivider()
            saveArea
        }
    }

    private var configuration: some View {
        VStack(alignment: .leading, spacing: DesignTokens.Spacing.small) {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                Text("连接配置")
                    .font(DesignTokens.Settings.sectionTitle)
                    .foregroundStyle(DesignTokens.textPrimary)
                    .padding(.leading, 2)
                Spacer()
                if editor.canUseSavedAsDefault {
                    Button("设为默认") { editor.useSavedAsDefault() }
                        .buttonStyle(.borderless)
                        .font(.system(size: DesignTokens.Typography.bodyMeta, weight: .medium))
                        .foregroundStyle(DesignTokens.Brand.accentInk)
                        .help("使用此方案已保存的配置作为日常翻译默认值")
                }
                HStack(spacing: 4) {
                    PanelMorphIcon(
                        systemName: editor.isDirty ? "pencil" : "checkmark.circle",
                        reduceMotion: reduceMotion
                    )
                    .frame(width: 13)
                    .accessibilityHidden(true)
                    Text(editor.isDirty ? "未保存" : "已保存")
                        .contentTransition(reduceMotion ? .identity : .opacity)
                }
                .font(DesignTokens.Typography.monoMetaFont(weight: .medium))
                .foregroundStyle(editor.isDirty ? DesignTokens.Status.warning : DesignTokens.textTertiary)
                .animation(
                    DesignTokens.Motion.easeOut(DesignTokens.Motion.controlStateDuration, reduceMotion: reduceMotion),
                    value: editor.isDirty
                )
                .accessibilityElement(children: .combine)
            }

            VStack(alignment: .leading, spacing: 0) {
                compactRow("方案名称", validationMessage: editor.nameValidationMessage) {
                    TextField("例如：OpenAI 或 智谱", text: draft.name)
                        .accessibilityLabel("方案名称")
                }
                OpticalDivider()
                compactRow("接口协议") {
                    HStack(spacing: 8) {
                        SettingsDropdown(
                            "接口协议",
                            selection: Binding(
                                get: { editor.selectedDraft.apiProtocol },
                                set: { editor.selectProtocol($0) }
                            ),
                            options: APIProtocol.allCases.map { ($0, $0.displayName) }
                        )
                        .fixedSize()
                        Spacer(minLength: 4)
                        Button("填入协议默认值") { editor.fillProtocolDefaults() }
                            .buttonStyle(.borderless)
                            .font(.system(size: DesignTokens.Typography.bodyMeta, weight: .medium))
                            .foregroundStyle(DesignTokens.Brand.accentInk)
                    }
                }
                OpticalDivider()
                compactRow("服务地址", validationMessage: editor.baseURLValidationMessage) {
                    TextField("https://…", text: draft.baseURL)
                        .font(.system(size: DesignTokens.Typography.bodyMeta, design: .monospaced))
                        .accessibilityLabel("服务地址")
                }
                OpticalDivider()
                compactRow("模型名称") {
                    TextField("模型名称", text: draft.model)
                        .font(.system(size: DesignTokens.Typography.bodyMeta, design: .monospaced))
                        .accessibilityLabel("模型名称")
                }
                if editor.selectedDraft.apiProtocol == .anthropic {
                    OpticalDivider()
                    compactRow("最大输出", validationMessage: editor.outputCapacityValidationMessage) {
                        TextField("自动识别", text: draft.anthropicMaxOutputTokensText)
                            .font(DesignTokens.Typography.monoMetaFont(size: DesignTokens.Typography.bodyMeta))
                            .accessibilityLabel("最大输出容量（tokens）")
                    }
                }
                OpticalDivider()
                compactRow("API Key") {
                    SecureField("API Key", text: draft.apiKey)
                        .accessibilityLabel("API Key")
                        .help("安全保存于 macOS 本地钥匙串")
                        .overlay(alignment: .trailing) {
                            Image(systemName: "key.fill")
                                .font(.system(size: DesignTokens.Typography.bodyMeta))
                                .foregroundStyle(DesignTokens.textTertiary)
                                .padding(.horizontal, 7)
                                .padding(.vertical, 2)
                                .background(Color(nsColor: .textBackgroundColor))
                                .padding(.trailing, 2)
                                .allowsHitTesting(false)
                                .accessibilityHidden(true)
                        }
                }
                OpticalDivider()
                DisclosureGroup("填写说明", isExpanded: $helpExpanded) {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("更换协议保留自定义地址和模型；空值与原协议默认值会更新。")
                        Text("服务地址填写提供方的接口地址，仅本机或局域网服务可使用 http://。API Key 保存到 macOS 钥匙串。")
                    }
                    .font(.system(size: DesignTokens.Typography.bodyMeta))
                    .foregroundStyle(DesignTokens.textTertiary)
                    .padding(.top, 6)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .font(.system(size: DesignTokens.Typography.bodyMeta))
                .foregroundStyle(DesignTokens.textSecondary)
                .settingsCardRow()
                .transaction { if reduceMotion { $0.animation = nil } }

                OpticalDivider()
                inlineConnectionTest
            }
            .padding(.horizontal, DesignTokens.Settings.cardHorizontalPadding)
            .padding(.vertical, DesignTokens.Settings.cardVerticalPadding)
            .settingsCard()
        }
        .textFieldStyle(.roundedBorder)
        .controlSize(.regular)
    }

    private var inlineConnectionTest: some View {
        let isStreaming = editor.testSession?.isStreaming == true
        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                PanelRoleButton(title: isStreaming ? "停止测试" : "测试连接", role: .secondary) {
                    isStreaming ? editor.stopTest() : editor.startTest()
                }
                .disabled(!editor.selectedDraft.isComplete && !isStreaming)

                if let phase = editor.testSession?.phase {
                    inlineTestStatus(phase)
                        .font(.system(size: DesignTokens.Typography.bodyMeta))
                } else {
                    Text(editor.baseURLValidationMessage
                        ?? editor.outputCapacityValidationMessage
                         ?? (editor.selectedDraft.isComplete
                             ? "测试当前草稿，不会保存。"
                             : "补全服务地址、模型名称和 API Key 后可测试。"))
                        .font(.system(size: DesignTokens.Typography.bodyMeta))
                        .foregroundStyle(DesignTokens.textTertiary)
                        .fixedSize(horizontal: false, vertical: true)
                }

                Spacer(minLength: 4)

                if let milliseconds = editor.testSession?.firstTokenLatency.milliseconds {
                    Text("首字 \(milliseconds) ms")
                        .font(DesignTokens.Typography.monoMetaFont(weight: .medium))
                        .foregroundStyle(DesignTokens.textTertiary)
                }
            }
            .frame(minHeight: DesignTokens.Panel.controlHeight)

            if let phase = editor.testSession?.phase { inlineTestDetail(phase) }
        }
        .padding(.vertical, 10)
    }

    @ViewBuilder
    private func inlineTestStatus(_ phase: TranslationSession.Phase) -> some View {
        switch phase.content {
        case .streaming, .detectingLanguage:
            HStack(spacing: 6) {
                ProgressView().controlSize(.small)
                Text("正在测试…").foregroundStyle(DesignTokens.textSecondary)
            }
        case .done:
            Label("连接成功", systemImage: "checkmark.circle.fill")
                .fontWeight(.medium)
                .foregroundStyle(DesignTokens.Status.success)
        case .failed:
            Label("连接失败", systemImage: "exclamationmark.triangle.fill")
                .fontWeight(.medium)
                .foregroundStyle(DesignTokens.Status.danger)
        case .cancelled:
            Label("测试已停止", systemImage: "stop.circle")
                .foregroundStyle(DesignTokens.textSecondary)
        default:
            Text("暂时无法测试").foregroundStyle(DesignTokens.textSecondary)
        }
    }

    @ViewBuilder
    private func inlineTestDetail(_ phase: TranslationSession.Phase) -> some View {
        let detail: (text: String, fontSize: CGFloat, color: Color)? = switch phase.content {
        case .failed(let message): (message, DesignTokens.Typography.bodyMeta, DesignTokens.Status.danger)
        default: phase.translation.isEmpty ? nil : (phase.translation, DesignTokens.Typography.bodyControl, DesignTokens.textPrimary)
        }
        if let detail {
            Text(detail.text)
                .font(.system(size: detail.fontSize))
                .foregroundStyle(detail.color)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(10)
                .settingsCard(background: DesignTokens.Panel.codeBackground, radius: 8)
        }
    }

    private func compactRow<Field: View>(
        _ title: String,
        validationMessage: String? = nil,
        @ViewBuilder field: () -> Field
    ) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .center, spacing: DesignTokens.Spacing.medium) {
                Text(title)
                    .font(DesignTokens.Settings.fieldLabel)
                    .foregroundStyle(DesignTokens.textSecondary)
                    .frame(width: 72, alignment: .leading)
                field()
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            if let validationMessage {
                SettingsWarningLabel(validationMessage)
                    .padding(.leading, 84)
            }
        }
        .padding(.vertical, DesignTokens.Settings.rowVerticalPadding)
        .frame(minHeight: 44)
    }

    private var saveArea: some View {
        HStack(spacing: 12) {
            PanelRoleButton(title: editor.isNew ? "放弃新增" : "恢复更改", role: .secondary) {
                editor.restore()
            }
            .disabled(!editor.isDirty)

            if let feedback = editor.feedback {
                Label(
                    feedback.text,
                    systemImage: feedback.isError ? "exclamationmark.triangle.fill" : "checkmark.circle.fill"
                )
                .font(.system(size: DesignTokens.Typography.bodyMeta))
                .foregroundStyle(feedback.isError ? DesignTokens.Status.danger : DesignTokens.Status.success)
                .lineLimit(1)
                .truncationMode(.tail)
                .help(feedback.text)
            }

            Spacer(minLength: 8)

            PanelRoleButton(title: "保存", role: .primary) {
                editor.save()
            }
            .disabled(!editor.isDirty || !editor.selectedDraft.hasValidAnthropicMaxOutputTokens)
            .keyboardShortcut("s", modifiers: .command)
        }
        .padding(.horizontal, 24)
        .frame(height: Self.footerHeight)
        .frame(maxWidth: 660, alignment: .leading)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(DesignTokens.Settings.background)
    }
}
