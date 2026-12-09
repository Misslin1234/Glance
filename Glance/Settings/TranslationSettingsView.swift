import AppKit
import SwiftUI

struct TranslationSettingsView: View {
    @Environment(SettingsStore.self) private var store
    let dictionaryCoordinator: LocalDictionaryCoordinator
    let availabilityStore: SystemTranslationAvailabilityStore
    @State private var downloadRequest: SystemTranslationDownloadRequest?
    @State private var confirmsDeletingFullDictionary = false

    init(
        dictionaryCoordinator: LocalDictionaryCoordinator,
        availabilityStore: SystemTranslationAvailabilityStore = SystemTranslationAvailabilityStore(port: SystemTranslationEngine.disabled)
    ) {
        self.dictionaryCoordinator = dictionaryCoordinator
        self.availabilityStore = availabilityStore
    }

    var body: some View {
        SettingsPage(title: "翻译", subtitle: "文字大小、翻译方向、本地极速翻译与离线词典，修改自动保存") {
            VStack(alignment: .leading, spacing: DesignTokens.Settings.sectionSpacing) {
                readingAndDirectionSection
                localSystemTranslationSection
                localDictionarySection
            }
        }
        .task { await availabilityStore.warmAll() }
        .systemTranslationDownload(request: $downloadRequest) { completion in
            await availabilityStore.handleDownloadCompletion(completion)
        }
        .alert("删除完整词典？", isPresented: $confirmsDeletingFullDictionary) {
            Button("删除", role: .destructive) { dictionaryCoordinator.deleteInstalledDictionary() }
            Button("取消", role: .cancel) {}
        } message: {
            Text("删除后将回退到内置高频词典，需要时可重新下载。")
        }
    }

    private var readingAndDirectionSection: some View {
        @Bindable var store = store
        let directionHint = store.automaticallySelectTargetLanguage
            ? "中文译成英语，其他语言译成简体中文；文字大小立即应用到译文面板、词典与追问窗口。"
            : "使用固定目标语言，源语言自动识别；文字大小立即应用到译文面板、词典与追问窗口。"

        return SettingsCardSection("阅读与方向", footer: directionHint) {
            SettingsLabeledRow("阅读字号") {
                HStack(spacing: DesignTokens.Spacing.small) {
                    if !store.readingTextSize.isStandard {
                        Button("重置") {
                            store.readingTextSize = .standard
                        }
                        .buttonStyle(.borderless)
                        .font(.system(size: DesignTokens.Typography.bodyMeta, weight: .medium))
                        .foregroundStyle(DesignTokens.Brand.accentInk)
                        .accessibilityLabel("重置为标准字号")
                        .help("恢复标准阅读字号（\(ReadingTextSize.standard.formattedBodySize)）")
                    }

                    HStack(spacing: 2) {
                        PanelRoleButton(role: .secondary) {
                            store.readingTextSize = store.readingTextSize.decremented
                        } label: {
                            Image(systemName: "minus")
                                .font(.system(size: DesignTokens.Typography.bodyMeta, weight: .semibold))
                                .frame(width: DesignTokens.Panel.controlHeight, height: DesignTokens.Panel.controlHeight)
                        }
                        .disabled(!store.readingTextSize.canDecrement)
                        .accessibilityLabel("减小阅读字号")
                        .help("减小阅读字号")

                        Text(store.readingTextSize.formattedBodySize)
                            .font(.system(size: DesignTokens.Typography.bodyControl, weight: .medium))
                            .monospacedDigit()
                            .foregroundStyle(DesignTokens.textPrimary)
                            .frame(minWidth: 64)
                            .multilineTextAlignment(.center)
                            .accessibilityLabel("当前阅读字号 \(store.readingTextSize.formattedBodySize)")

                        PanelRoleButton(role: .secondary) {
                            store.readingTextSize = store.readingTextSize.incremented
                        } label: {
                            Image(systemName: "plus")
                                .font(.system(size: DesignTokens.Typography.bodyMeta, weight: .semibold))
                                .frame(width: DesignTokens.Panel.controlHeight, height: DesignTokens.Panel.controlHeight)
                        }
                        .disabled(!store.readingTextSize.canIncrement)
                        .accessibilityLabel("增大阅读字号")
                        .help("增大阅读字号")
                    }
                }
            }
            .settingsCardRow()

            inlineReadingSample.padding(.bottom, 12)
            OpticalDivider()

            SettingsLabeledRow("目标语言") {
                SettingsDropdown(
                    "目标语言",
                    selection: $store.translationTargetMode,
                    options: TranslationTargetMode.allCases.map { ($0, $0.displayName) }
                )
                .fixedSize()
            }
            .settingsCardRow()
        }
    }

    private var inlineReadingSample: some View {
        let textSize = store.readingTextSize
        let originalSize = DesignTokens.Typography.size(DesignTokens.Typography.panelOriginal, textSize: textSize)
        let bodySize = DesignTokens.Typography.size(DesignTokens.Typography.bodyReading, textSize: textSize)
        let originalSpacing = DesignTokens.Typography.lineSpacing(DesignTokens.Typography.originalLineSpacing, textSize: textSize)
        let translationSpacing = DesignTokens.Typography.lineSpacing(DesignTokens.Typography.translationLineSpacing, textSize: textSize)
        return VStack(alignment: .leading, spacing: 6) {
            Text("Clear layouts make everyday reading effortless.")
                .font(.system(size: originalSize))
                .lineSpacing(originalSpacing)
                .foregroundStyle(DesignTokens.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
            Text("清晰的文字排版让日常查词与阅读自然顺眼。")
                .font(.system(size: bodySize))
                .lineSpacing(translationSpacing)
                .foregroundStyle(DesignTokens.textPrimary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(DesignTokens.InteractionStates.fieldFill, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .accessibilityHidden(true)
    }

    private var localSystemTranslationSection: some View {
        @Bindable var store = store
        let footerText = store.prefersLocalSystemTranslation
            ? "语言包按双向安装。已安装语言包的日常翻译优先在本地完成，可随时一键「云端精译」；未安装或命中术语表时自动走云端。截图默认「\(store.screenshotTranslationMode.displayName)」，面板内可临时切换。"
            : "已关闭本地极速翻译，日常翻译将直接发往云端服务。截图默认「\(store.screenshotTranslationMode.displayName)」，面板内可临时切换。"

        return SettingsCardSection("本地极速翻译与截图", footer: footerText) {
            SettingsLabeledRow("优先使用本地极速翻译") {
                Toggle("优先使用本地极速翻译", isOn: $store.prefersLocalSystemTranslation)
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .accessibilityLabel("优先使用本地极速翻译")
            }
            .settingsCardRow()

            ForEach(SystemLanguagePair.corePairs, id: \.pair.id) { item in
                OpticalDivider()
                systemLanguagePairRow(title: item.title, pair: item.pair)
            }

            OpticalDivider()

            SettingsLabeledRow("截图翻译方式") {
                Picker("截图翻译方式", selection: $store.screenshotTranslationMode) {
                    ForEach(ScreenshotTranslationMode.allCases, id: \.self) { mode in
                        Text(mode.displayName).tag(mode)
                    }
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                .frame(width: 220)
            }
            .settingsCardRow()
        }
    }

    private func systemLanguagePairRow(title: String, pair: SystemLanguagePair) -> some View {
        SettingsLabeledRow(title) {
            switch availabilityStore.status(for: pair) {
            case .installed:
                Label("已安装", systemImage: "checkmark.circle.fill")
                    .font(.system(size: DesignTokens.Typography.bodyMeta, weight: .medium))
                    .foregroundStyle(DesignTokens.Status.success)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("\(title)：已安装")
            case .supportedNotInstalled:
                if availabilityStore.isDownloadingInBackground(pair) {
                    HStack(spacing: 8) {
                        HStack(spacing: 6) {
                            ProgressView().controlSize(.small)
                            Text("后台下载中")
                                .font(.system(size: DesignTokens.Typography.bodyMeta))
                                .foregroundStyle(DesignTokens.textSecondary)
                        }
                        .help("系统正在后台下载离线语言包，完成后会自动切换为已安装；可在「系统设置 → 通用 → 语言与地区 → 翻译语言」中查看进度。")
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel("\(title)：后台下载中")

                        Button("系统管理") {
                            if let url = URL(string: "x-apple.systempreferences:com.apple.Localization-Settings.extension") {
                                NSWorkspace.shared.open(url)
                            }
                        }
                        .controlSize(.small)
                        .help("打开系统设置「语言与地区」查看进度或取消系统下载。")
                        .accessibilityLabel("系统管理 \(title) 语言包")

                        Button("重置状态") {
                            availabilityStore.stopBackgroundDownloadTracking(for: pair)
                        }
                        .buttonStyle(.borderless)
                        .font(.system(size: DesignTokens.Typography.bodyMeta))
                        .foregroundStyle(DesignTokens.textSecondary)
                        .help("停止跟踪后台下载并恢复下载按钮。")
                        .accessibilityLabel("重置 \(title) 后台下载状态")
                    }
                } else {
                    Button(downloadRequest?.pair == pair ? "准备中…" : "下载") {
                        downloadRequest = SystemTranslationDownloadRequest(pair: pair)
                    }
                    .controlSize(.small)
                    .disabled(downloadRequest != nil)
                    .accessibilityLabel("下载 \(title) 语言包")
                }
            case .unsupported:
                Text("系统不支持")
                    .font(.system(size: DesignTokens.Typography.bodyMeta))
                    .foregroundStyle(DesignTokens.textTertiary)
                    .accessibilityLabel("\(title)：系统不支持")
            case nil:
                Text("检测中…")
                    .font(.system(size: DesignTokens.Typography.bodyMeta))
                    .foregroundStyle(DesignTokens.textTertiary)
            }
        }
        .settingsCardRow()
    }

    private var localDictionarySection: some View {
        let card = dictionaryCoordinator.presentation
        return SettingsCardSection("本地词典", footer: card.detailText) {
            VStack(alignment: .leading, spacing: DesignTokens.Spacing.small) {
                SettingsLabeledRow("当前词典") {
                    Text(card.statusTitle)
                        .font(.system(size: DesignTokens.Typography.bodyControl))
                        .foregroundStyle(DesignTokens.textSecondary)
                }
                if card.isDownloading {
                    VStack(alignment: .leading, spacing: 8) {
                        if let progress = card.progress {
                            ProgressView(value: progress, total: 1.0)
                                .progressViewStyle(.linear)
                                .accessibilityLabel("完整词典下载进度")
                        } else {
                            ProgressView()
                                .progressViewStyle(.linear)
                                .accessibilityLabel("正在下载完整词典")
                        }
                        if let cancelTitle = card.cancelActionTitle {
                            HStack {
                                Spacer()
                                PanelRoleButton(title: cancelTitle, role: .secondary) {
                                    dictionaryCoordinator.cancelDownload()
                                }
                            }
                        }
                    }
                }
                if let errorMessage = card.errorMessage {
                    SettingsWarningLabel(errorMessage)
                }
            }
            .settingsCardRow()

            if let primaryActionTitle = card.primaryActionTitle {
                OpticalDivider()
                HStack {
                    PanelRoleButton(
                        title: primaryActionTitle,
                        role: card.isPrimaryActionDestructive ? .destructiveText : .secondary,
                        buttonRole: card.isPrimaryActionDestructive ? .destructive : nil
                    ) {
                        if card.isPrimaryActionDestructive {
                            confirmsDeletingFullDictionary = true
                        } else {
                            dictionaryCoordinator.performPrimaryAction()
                        }
                    }
                    Spacer()
                }
                .settingsCardRow()
            }
        }
    }
}
