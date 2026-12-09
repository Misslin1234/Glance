import AppKit
import os
import QuartzCore
import SwiftUI

enum DesignTokens {
    private static let highContrastOverrideStorage = OSAllocatedUnfairLock<Bool?>(initialState: nil)

    static var highContrastOverride: Bool? {
        get { highContrastOverrideStorage.withLock { $0 } }
        set { highContrastOverrideStorage.withLock { $0 = newValue } }
    }
    private static func srgb(_ hex: UInt32, alpha: CGFloat = 1) -> NSColor {
        NSColor(
            srgbRed: CGFloat((hex >> 16) & 0xFF) / 255.0,
            green: CGFloat((hex >> 8) & 0xFF) / 255.0,
            blue: CGFloat(hex & 0xFF) / 255.0,
            alpha: alpha
        )
    }

    private static func srgbColor(_ hex: UInt32, alpha: CGFloat = 1) -> Color {
        Color(nsColor: srgb(hex, alpha: alpha))
    }

    static func dynamicNSColor(
        light: UInt32,
        lightAlpha: CGFloat = 1,
        dark: UInt32,
        darkAlpha: CGFloat = 1,
        highContrastLight: UInt32? = nil,
        highContrastLightAlpha: CGFloat? = nil,
        highContrastDark: UInt32? = nil,
        highContrastDarkAlpha: CGFloat? = nil
    ) -> NSColor {
        NSColor(name: nil) { appearance in
            let match = appearance.bestMatch(from: [
                .accessibilityHighContrastDarkAqua,
                .accessibilityHighContrastAqua,
                .darkAqua,
                .aqua,
            ])
            let isDark = match == .darkAqua || match == .accessibilityHighContrastDarkAqua
            let isHighContrast = highContrastOverride
                ?? (match == .accessibilityHighContrastDarkAqua
                    || match == .accessibilityHighContrastAqua
                    || NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast)
            if isDark {
                return isHighContrast
                    ? srgb(highContrastDark ?? dark, alpha: highContrastDarkAlpha ?? darkAlpha)
                    : srgb(dark, alpha: darkAlpha)
            }
            return isHighContrast
                ? srgb(highContrastLight ?? light, alpha: highContrastLightAlpha ?? lightAlpha)
                : srgb(light, alpha: lightAlpha)
        }
    }

    private static func dynamicColor(
        light: UInt32,
        lightAlpha: CGFloat = 1,
        dark: UInt32,
        darkAlpha: CGFloat = 1,
        highContrastLight: UInt32? = nil,
        highContrastLightAlpha: CGFloat? = nil,
        highContrastDark: UInt32? = nil,
        highContrastDarkAlpha: CGFloat? = nil
    ) -> Color {
        Color(nsColor: dynamicNSColor(
            light: light,
            lightAlpha: lightAlpha,
            dark: dark,
            darkAlpha: darkAlpha,
            highContrastLight: highContrastLight,
            highContrastLightAlpha: highContrastLightAlpha,
            highContrastDark: highContrastDark,
            highContrastDarkAlpha: highContrastDarkAlpha
        ))
    }

    enum Brand {
        static let cobalt = srgbColor(0x1E3A9F)
        static let cobaltBright = srgbColor(0x5B82FF)
        static let cyan = srgbColor(0x0EA5E9)
        static let cyanBright = srgbColor(0x38BDF8)

        static let primaryAction = dynamicColor(light: 0x1E3A9F, dark: 0x38BDF8)
        static let primaryActionHover = dynamicColor(light: 0x172E80, dark: 0x0EA5E9)
        static let primaryActionInk = dynamicColor(light: 0xFFFFFF, dark: 0x11141C)
        static let controlTint = dynamicColor(light: 0x1E3A9F, dark: 0x2563EB)

        static let accentInk = dynamicColor(
            light: 0x1E3A9F,
            dark: 0x38BDF8,
            highContrastLight: 0x142A7A,
            highContrastDark: 0x7DD3FC
        )
        static let accentSoftFill = dynamicColor(light: 0x1E3A9F, lightAlpha: 0.09, dark: 0x38BDF8, darkAlpha: 0.16)
        static let starAmber = dynamicColor(light: 0xB45309, dark: 0xFBBF24)
    }

    enum Status {
        static let success = dynamicColor(light: 0x15803D, dark: 0x4ADE80)
        static let warning = dynamicColor(light: 0xB45309, dark: 0xFBBF24)
        static let danger = dynamicColor(light: 0xB91C1C, dark: 0xF87171)
    }

    enum Chrome {
        static let panelRadius: CGFloat = 14
        static let borderWidth: CGFloat = 0.75
        static let shadowRadius: CGFloat = 30
        static let shadowYOffset: CGFloat = 12

        static let background = dynamicColor(light: 0xFAFBFD, dark: 0x151821)
        static let hairlineBorder = dynamicColor(
            light: 0x121C34, lightAlpha: 0.13,
            dark: 0xDCE6FF, darkAlpha: 0.11,
            highContrastLightAlpha: 0.38,
            highContrastDarkAlpha: 0.36
        )
        static let subtleDivider = dynamicColor(
            light: 0x121C34, lightAlpha: 0.075,
            dark: 0xDCE6FF, darkAlpha: 0.08,
            highContrastLightAlpha: 0.26,
            highContrastDarkAlpha: 0.26
        )
        static let quoteRule = dynamicColor(
            light: 0x121C34, lightAlpha: 0.17,
            dark: 0xDCE6FF, darkAlpha: 0.18,
            highContrastLightAlpha: 0.42,
            highContrastDarkAlpha: 0.42
        )
        static let darkTopLuminance = dynamicColor(light: 0xDCE6FF, lightAlpha: 0, dark: 0xDCE6FF, darkAlpha: 0.09)
        static let shadowColor = dynamicColor(light: 0x101A38, lightAlpha: 0.10, dark: 0x000000, darkAlpha: 0.46)
    }

    enum Panel {
        static let cardRadius: CGFloat = 10
        static let controlHeight: CGFloat = 28
        static let codeBackground = dynamicColor(light: 0xF3F5F9, dark: 0x1C202C)
    }

    static let textPrimary = dynamicColor(
        light: 0x151824,
        dark: 0xEDF0F7,
        highContrastLight: 0x090B12,
        highContrastDark: 0xFFFFFF
    )
    static let textSecondary = dynamicColor(
        light: 0x525C70,
        dark: 0x98A2B5,
        highContrastLight: 0x2B3345,
        highContrastDark: 0xC6D0E3
    )
    static let textTertiary = dynamicColor(
        light: 0x5E687D,
        dark: 0x8690A6,
        highContrastLight: 0x3A4358,
        highContrastDark: 0xB0BCD2
    )
    static let textStreaming = dynamicColor(
        light: 0x151824, lightAlpha: 0.68,
        dark: 0xEDF0F7, darkAlpha: 0.68,
        highContrastLight: 0x090B12, highContrastLightAlpha: 0.85,
        highContrastDark: 0xFFFFFF, highContrastDarkAlpha: 0.86
    )
    static var accent: Color { Brand.accentInk }

    enum InteractionStates {
        static let hoverFill = dynamicColor(light: 0x121C34, lightAlpha: 0.075, dark: 0xDCE6FF, darkAlpha: 0.11)
        static let pressedFill = dynamicColor(light: 0x121C34, lightAlpha: 0.13, dark: 0xDCE6FF, darkAlpha: 0.17)
        static let fieldFill = dynamicColor(light: 0x121C34, lightAlpha: 0.048, dark: 0xDCE6FF, darkAlpha: 0.065)
        static let controlFillRadius: CGFloat = 7
    }

    enum Typography {
        static let displayHeadword: CGFloat = 26
        static let displayHeading: CGFloat = 20
        static let displaySubheading: CGFloat = 17
        static let bodyReading: CGFloat = 15.5
        static let bodyControl: CGFloat = 13
        static let bodyMeta: CGFloat = 13
        static let monoMeta: CGFloat = 11

        static let translation: CGFloat = bodyReading
        static let panelTranslation: CGFloat = bodyReading
        static let panelOriginal: CGFloat = bodyControl
        static let hintBarKey: CGFloat = bodyControl
        static let chrome: CGFloat = bodyMeta
        static let meta: CGFloat = bodyMeta
        static let chromeFloor: CGFloat = bodyMeta
        static let dictionaryHeadwordOffset: CGFloat = displayHeadword - bodyReading
        static let heading1Offset: CGFloat = displayHeading - bodyReading
        static let heading2Offset: CGFloat = displaySubheading - bodyReading

        static let translationLineSpacing: CGFloat = 7.0
        static let originalLineSpacing: CGFloat = 4.5
        static let headingSpacingBefore: CGFloat = 12
        static let cjkThinSpace = "\u{2009}"

        static func size(_ base: CGFloat, textSize: ReadingTextSize) -> CGFloat {
            max(base + textSize.cgFloatOffset, chromeFloor)
        }

        static func fontScale(for textSize: ReadingTextSize) -> CGFloat {
            size(bodyReading, textSize: textSize) / bodyReading
        }

        static func lineSpacing(_ base: CGFloat, scale: CGFloat) -> CGFloat {
            base * scale
        }

        static func lineSpacing(_ base: CGFloat, textSize: ReadingTextSize) -> CGFloat {
            lineSpacing(base, scale: fontScale(for: textSize))
        }

        static func displaySerifFont(size: CGFloat, weight: NSFont.Weight = .medium) -> Font {
            if let descriptor = NSFont.systemFont(ofSize: size, weight: weight).fontDescriptor.withDesign(.serif),
               let font = NSFont(descriptor: descriptor, size: size) {
                return Font(font)
            }
            return .system(size: size, weight: .regular, design: .serif)
        }

        static func monoMetaFont(size: CGFloat = monoMeta, weight: Font.Weight = .regular) -> Font {
            .system(size: max(size, monoMeta), weight: weight, design: .monospaced).monospacedDigit()
        }

        static func needsCJKSpacing(between lhs: Unicode.Scalar, and rhs: Unicode.Scalar) -> Bool {
            (isCJKIdeograph(lhs) && isASCIILatinOrDigit(rhs))
                || (isASCIILatinOrDigit(lhs) && isCJKIdeograph(rhs))
        }

        static func cjkSpaced(_ text: String) -> String {
            let scalars = text.unicodeScalars
            guard !scalars.isEmpty else { return text }

            var hasBoundary = false
            var previous: Unicode.Scalar?
            for scalar in scalars {
                if let previous, needsCJKSpacing(between: previous, and: scalar) {
                    hasBoundary = true
                    break
                }
                previous = scalar
            }
            guard hasBoundary else { return text }

            var output = String.UnicodeScalarView()
            output.reserveCapacity(scalars.count + 8)
            let thinSpace = Unicode.Scalar(0x2009)!
            previous = nil
            for scalar in scalars {
                if let previous, needsCJKSpacing(between: previous, and: scalar) {
                    output.append(thinSpace)
                }
                output.append(scalar)
                previous = scalar
            }
            return String(output)
        }

        private static func isCJKIdeograph(_ scalar: Unicode.Scalar) -> Bool {
            let value = scalar.value
            return (0x4E00...0x9FFF).contains(value)
                || (0x3400...0x4DBF).contains(value)
                || (0xF900...0xFAFF).contains(value)
        }

        private static func isASCIILatinOrDigit(_ scalar: Unicode.Scalar) -> Bool {
            let value = scalar.value
            return (0x30...0x39).contains(value)
                || (0x41...0x5A).contains(value)
                || (0x61...0x7A).contains(value)
        }
    }

    enum Spacing {
        static let tight: CGFloat = 4
        static let small: CGFloat = 8
        static let medium: CGFloat = 12
        static let large: CGFloat = 16
        static let xLarge: CGFloat = 20
    }

    enum Settings {
        static let initialWidth: CGFloat = 860
        static let initialHeight: CGFloat = 620
        static let minimumWidth: CGFloat = 780
        static let minimumHeight: CGFloat = 540
        static let navigationBottomPadding: CGFloat = 16
        static var navigationBackground: Color { sidebarBackground }
        static let navigationHoverFill = dynamicColor(light: 0x121C34, lightAlpha: 0.05, dark: 0xDCE6FF, darkAlpha: 0.08)
        static let navigationSelectedBorder = dynamicColor(light: 0x1E3A9F, lightAlpha: 0.22, dark: 0x38BDF8, darkAlpha: 0.28)
        static let navigationPressedFill = dynamicColor(light: 0x1E3A9F, lightAlpha: 0.14, dark: 0xDCE6FF, darkAlpha: 0.18)
        static let sidebarWidth: CGFloat = 172
        static let providerListWidth: CGFloat = 204
        static let providerRowPadding: CGFloat = 10
        static let contentWidth: CGFloat = 640
        static let pageHorizontalPadding: CGFloat = 32
        static let cardHorizontalPadding: CGFloat = 16
        static let cardVerticalPadding: CGFloat = 4
        static let rowMinHeight: CGFloat = 42
        static let rowVerticalPadding: CGFloat = 9
        static let sectionSpacing: CGFloat = 22
        static let pageTitle = Font.system(size: 22, weight: .semibold)
        static let sectionTitle = Font.system(size: Typography.bodyControl, weight: .semibold)
        static let fieldLabel = Font.system(size: Typography.bodyControl, weight: .medium)
        static var secondaryText: Color { DesignTokens.textSecondary }
        static let background = dynamicColor(light: 0xF3F5FA, dark: 0x11131A)
        static let sidebarBackground = dynamicColor(light: 0xEEF1F7, dark: 0x0E1017)
        static let cardRadius: CGFloat = 11
        static let cardBackground = dynamicColor(light: 0xFAFBFD, dark: 0x171B24)
        static let keyWellRadius: CGFloat = 6
        static var keyWellBackground: Color { InteractionStates.fieldFill }
        static var recordingBackground: Color { Status.warning.opacity(0.12) }
    }

    enum Input {
        static let compactWidth: CGFloat = 580
        static let splitWidth: CGFloat = 800
        static let splitSourcePaneWidth: CGFloat = 388
        static let horizontalInset: CGFloat = 18
        static let capsuleCornerRadius: CGFloat = 16
        static let topBarHeight: CGFloat = 42
        static let idleMinHeight: CGFloat = 152
        static let idleMaxHeight: CGFloat = 320
        static let expandedMinHeight: CGFloat = 224
        static let expandedMaxHeight: CGFloat = 560
        static let splitMinHeight: CGFloat = 360
        static let splitMaxHeight: CGFloat = 540
        static let idleEditorMinHeight: CGFloat = 68
        static let idleEditorMaxHeight: CGFloat = 200
        static let expandedSourceMinHeight: CGFloat = 42
        static let expandedSourceMaxHeight: CGFloat = 112
        static let autoSplitLineThreshold = 4
        static let autoSplitCharacterThreshold = 220
    }

    enum FollowUp {
        static let initialSize = NSSize(width: 780, height: 620)
        static let minimumSize = NSSize(width: 480, height: 460)
        static let readingWidth: CGFloat = 600
        static let contentInset: CGFloat = 24
        static let turnSpacing: CGFloat = 28
        static let inputMinimumHeight: CGFloat = 36
        static let inputMaximumHeight: CGFloat = 128
        static let topBarHeight: CGFloat = 42
        static let trafficLightClearance: CGFloat = 76
        static let sourceDrawerWidth: CGFloat = 248
        static let wideLayoutBreakpoint: CGFloat = 720
        static let stickyStripMaxHeight: CGFloat = 176
        static let topicTitleMaxCharacters = 22
    }

    enum Favorites {
        static let initialSize = NSSize(width: 880, height: 600)
        static let minimumSize = NSSize(width: 720, height: 480)
        static let sidebarMinimum: CGFloat = 240
        static let sidebarIdeal: CGFloat = 272
        static let sidebarMaximum: CGFloat = 320
        static let detailMinimum: CGFloat = 440
        static let readingWidth: CGFloat = 560
    }

    enum Motion {
        static var caTimingFunction: CAMediaTimingFunction {
            CAMediaTimingFunction(controlPoints: 0.22, 1, 0.36, 1)
        }

        static let panelAppearDuration: TimeInterval = 0.18
        static let panelDismissDuration: TimeInterval = 0.16
        static let panelRise: CGFloat = 8
        static let panelAppearScale: CGFloat = 0.98
        static let discreteHeightDuration: TimeInterval = 0.18
        static let hintBarAppearDuration: TimeInterval = 0.16
        static let hintBarDismissDuration: TimeInterval = 0.14
        static let hintBarRise: CGFloat = 6
        static let controlHoverDuration: TimeInterval = 0.16
        static let controlStateDuration: TimeInterval = 0.16
        static let panelReplaceDuration: TimeInterval = 0.16
        static let panelHandoffMaxOffset: CGFloat = 16
        static let panelHandoffScale: CGFloat = 0.96
        static let hintBarContractScale: CGFloat = 0.94

        static func easeOut(_ duration: TimeInterval, reduceMotion: Bool) -> Animation? {
            reduceMotion ? nil : .timingCurve(0.22, 1, 0.36, 1, duration: duration)
        }

        @MainActor
        static func shouldReduceMotion(override: Bool?, environment: Bool) -> Bool {
            override ?? (environment || NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
        }
    }
}

private struct GlanceReduceMotionOverrideKey: EnvironmentKey {
    static let defaultValue: Bool? = nil
}

extension EnvironmentValues {
    var glanceReduceMotionOverride: Bool? {
        get { self[GlanceReduceMotionOverrideKey.self] }
        set { self[GlanceReduceMotionOverrideKey.self] = newValue }
    }
}

extension View {
    func settingsCard(
        background: Color = DesignTokens.Settings.cardBackground,
        radius: CGFloat = DesignTokens.Settings.cardRadius
    ) -> some View {
        self
            .background(background, in: RoundedRectangle(cornerRadius: radius, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .strokeBorder(DesignTokens.Chrome.hairlineBorder, lineWidth: DesignTokens.Chrome.borderWidth)
            }
    }
}
