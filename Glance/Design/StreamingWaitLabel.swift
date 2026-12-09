import AppKit
import SwiftUI

struct StreamingWaitLabel: View {
    let text: String
    var isAnimating: Bool = true
    var reduceMotionOverride: Bool? = nil
    @Environment(\.accessibilityReduceMotion) private var envReduceMotion
    @Environment(\.glanceReduceMotionOverride) private var envReduceMotionOverride
    @State private var dimmed = false

    private var isReduced: Bool {
        DesignTokens.Motion.shouldReduceMotion(
            override: reduceMotionOverride ?? envReduceMotionOverride,
            environment: envReduceMotion
        )
    }

    private var shouldAnimate: Bool {
        isAnimating && !isReduced
    }

    nonisolated static func opacity(isAnimating: Bool, dimmed: Bool) -> Double {
        isAnimating && dimmed ? 0.5 : 1.0
    }

    var body: some View {
        Text(text)
            .font(DesignTokens.Typography.monoMetaFont())
            .foregroundStyle(DesignTokens.textTertiary)
            .opacity(Self.opacity(isAnimating: shouldAnimate, dimmed: dimmed))
            .task(id: shouldAnimate) {
                guard shouldAnimate else {
                    var transaction = Transaction(animation: nil)
                    transaction.disablesAnimations = true
                    withTransaction(transaction) {
                        dimmed = false
                    }
                    return
                }
                dimmed = false
                withAnimation(.easeInOut(duration: 0.9).repeatForever(autoreverses: true)) {
                    dimmed = true
                }
            }
    }
}
