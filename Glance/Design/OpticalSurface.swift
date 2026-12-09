import AppKit
import SwiftUI

struct GlanceBracketMark: View {
    var size: CGFloat = 14
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        Canvas { ctx, sz in
            let w = sz.width
            let h = sz.height
            let strokeStyle = StrokeStyle(lineWidth: max(1.5, w * 0.13), lineCap: .round, lineJoin: .round)
            let r = w * 0.18
            let bracketColor = colorScheme == .dark ? DesignTokens.Brand.cobaltBright : DesignTokens.Brand.cobalt
            let beamColor = colorScheme == .dark ? DesignTokens.Brand.cyanBright : DesignTokens.Brand.cyan

            func bracketPath(xTip: CGFloat, xCorner: CGFloat, xEdge: CGFloat) -> Path {
                var path = Path()
                path.move(to: CGPoint(x: xTip, y: h * 0.14))
                path.addLine(to: CGPoint(x: xCorner, y: h * 0.14))
                path.addQuadCurve(to: CGPoint(x: xEdge, y: h * 0.14 + r), control: CGPoint(x: xEdge, y: h * 0.14))
                path.addLine(to: CGPoint(x: xEdge, y: h * 0.86 - r))
                path.addQuadCurve(to: CGPoint(x: xCorner, y: h * 0.86), control: CGPoint(x: xEdge, y: h * 0.86))
                path.addLine(to: CGPoint(x: xTip, y: h * 0.86))
                return path
            }

            ctx.stroke(bracketPath(xTip: w * 0.34, xCorner: w * 0.18 + r, xEdge: w * 0.16), with: .color(bracketColor), style: strokeStyle)
            ctx.stroke(bracketPath(xTip: w * 0.66, xCorner: w * 0.82 - r, xEdge: w * 0.84), with: .color(bracketColor), style: strokeStyle)

            var upperBeam = Path()
            upperBeam.move(to: CGPoint(x: w * 0.30, y: h * 0.42))
            upperBeam.addLine(to: CGPoint(x: w * 0.64, y: h * 0.42))
            upperBeam.addQuadCurve(to: CGPoint(x: w * 0.72, y: h * 0.50), control: CGPoint(x: w * 0.72, y: h * 0.42))
            upperBeam.addLine(to: CGPoint(x: w * 0.72, y: h * 0.56))
            ctx.drawLayer { layer in
                layer.clip(to: Path(CGRect(x: 0, y: 0, width: w, height: h * 0.56)))
                layer.stroke(upperBeam, with: .color(beamColor), style: strokeStyle)
            }

            var lowerReturn = Path()
            lowerReturn.move(to: CGPoint(x: w * 0.72, y: h * 0.56))
            lowerReturn.addQuadCurve(to: CGPoint(x: w * 0.64, y: h * 0.64), control: CGPoint(x: w * 0.72, y: h * 0.64))
            lowerReturn.addLine(to: CGPoint(x: w * 0.48, y: h * 0.64))
            ctx.stroke(lowerReturn, with: .color(bracketColor), style: strokeStyle)
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

struct OpticalDivider: View {
    var axis: Axis = .horizontal

    var body: some View {
        Rectangle()
            .fill(DesignTokens.Chrome.subtleDivider)
            .frame(
                width: axis == .vertical ? 0.5 : nil,
                height: axis == .horizontal ? 0.5 : nil
            )
            .accessibilityHidden(true)
    }
}

struct WindowBackdropGlass: NSViewRepresentable {
    var material: NSVisualEffectView.Material = .hudWindow
    var cornerRadius: CGFloat = DesignTokens.Chrome.panelRadius

    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.wantsLayer = true
        updateNSView(view, context: context)
        return view
    }

    func updateNSView(_ view: NSVisualEffectView, context: Context) {
        view.material = material
        view.blendingMode = .behindWindow
        view.state = .active
        view.layer?.cornerRadius = cornerRadius
        view.layer?.cornerCurve = .continuous
        view.layer?.masksToBounds = cornerRadius > 0
    }
}

enum OpticalSurfaceStyle: Equatable, Sendable {
    case readingPanel
    case translucentBar(material: NSVisualEffectView.Material = .hudWindow)
    case window
}

struct OpticalPanelSurfaceModifier: ViewModifier {
    static let translucentBarTintOpacity: Double = 0.88

    var radius: CGFloat = DesignTokens.Chrome.panelRadius
    var style: OpticalSurfaceStyle = .readingPanel
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast

    private var usesOpaqueFallback: Bool {
        reduceTransparency || contrast == .increased
    }

    func body(content: Content) -> some View {
        switch style {
        case .window:
            content.background {
                DesignTokens.Chrome.background
                    .ignoresSafeArea()
            }

        case .readingPanel:
            let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
            let innerShape = RoundedRectangle(cornerRadius: max(radius - 0.5, 0), style: .continuous)
            content
                .background(DesignTokens.Chrome.background, in: shape)
                .clipShape(shape)
                .overlay {
                    ZStack {
                        if colorScheme == .dark, !usesOpaqueFallback {
                            innerShape
                                .strokeBorder(
                                    LinearGradient(
                                        colors: [DesignTokens.Chrome.darkTopLuminance, .clear],
                                        startPoint: .top,
                                        endPoint: .bottom
                                    ),
                                    lineWidth: 0.5
                                )
                                .padding(0.5)
                        }
                        shape.strokeBorder(DesignTokens.Chrome.hairlineBorder, lineWidth: DesignTokens.Chrome.borderWidth)
                    }
                    .allowsHitTesting(false)
                }

        case .translucentBar(let material):
            let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
            let tintOpacity: Double = usesOpaqueFallback ? 1.0 : Self.translucentBarTintOpacity
            content
                .background {
                    ZStack {
                        if !usesOpaqueFallback {
                            WindowBackdropGlass(material: material, cornerRadius: radius)
                        }
                        shape.fill(DesignTokens.Chrome.background.opacity(tintOpacity))
                    }
                }
                .clipShape(shape)
                .overlay {
                    shape
                        .strokeBorder(DesignTokens.Chrome.hairlineBorder, lineWidth: DesignTokens.Chrome.borderWidth)
                        .allowsHitTesting(false)
                }
        }
    }
}

struct OpticalTitlebarDragRegion: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView {
        OpticalTitlebarDragView()
    }

    func updateNSView(_ nsView: NSView, context: Context) {}
}

private final class OpticalTitlebarDragView: NSView {
    override var mouseDownCanMoveWindow: Bool { true }

    override func mouseDown(with event: NSEvent) {
        window?.performDrag(with: event)
    }
}

struct ScrollEdgeFadeState: Equatable, Sendable {
    var showTop: Bool = false
    var showBottom: Bool = false

    static func evaluate(
        contentOffsetY: CGFloat,
        contentHeight: CGFloat,
        visibleHeight: CGFloat,
        contentInsetTop: CGFloat = 0,
        contentInsetBottom: CGFloat = 0,
        threshold: CGFloat = 1
    ) -> ScrollEdgeFadeState {
        let totalContent = contentHeight + contentInsetTop + contentInsetBottom
        guard totalContent > visibleHeight + threshold else {
            return ScrollEdgeFadeState(showTop: false, showBottom: false)
        }
        let scrolledFromTop = contentOffsetY + contentInsetTop
        let remainingBottom = contentHeight + contentInsetBottom - contentOffsetY - visibleHeight
        return ScrollEdgeFadeState(
            showTop: scrolledFromTop > threshold,
            showBottom: remainingBottom > threshold
        )
    }

    static func from(_ geometry: ScrollGeometry, threshold: CGFloat = 1) -> ScrollEdgeFadeState {
        evaluate(
            contentOffsetY: geometry.contentOffset.y,
            contentHeight: geometry.contentSize.height,
            visibleHeight: geometry.containerSize.height,
            contentInsetTop: geometry.contentInsets.top,
            contentInsetBottom: geometry.contentInsets.bottom,
            threshold: threshold
        )
    }
}

struct OpticalScrollEdgeFadeModifier: ViewModifier {
    var topFade: CGFloat = 6
    var bottomFade: CGFloat = 14
    var showTop: Bool = true
    var showBottom: Bool = true

    func body(content: Content) -> some View {
        let activeTop = showTop ? topFade : 0
        let activeBottom = showBottom ? bottomFade : 0
        content.mask {
            VStack(spacing: 0) {
                LinearGradient(colors: activeTop > 0 ? [.clear, .black] : [.black, .black], startPoint: .top, endPoint: .bottom)
                    .frame(height: activeTop)
                Rectangle().fill(.black)
                LinearGradient(colors: activeBottom > 0 ? [.black, .clear] : [.black, .black], startPoint: .top, endPoint: .bottom)
                    .frame(height: activeBottom)
            }
        }
    }
}

struct LeadingMarginRuleModifier: ViewModifier {
    var width: CGFloat = 1.5
    var leadingPadding: CGFloat = 10
    var verticalInset: CGFloat = 2
    var opacity: Double = 1.0

    func body(content: Content) -> some View {
        content
            .padding(.leading, leadingPadding)
            .overlay(alignment: .leading) {
                RoundedRectangle(cornerRadius: width / 2, style: .continuous)
                    .fill(DesignTokens.Chrome.quoteRule)
                    .opacity(opacity)
                    .frame(width: width)
                    .padding(.vertical, verticalInset)
                    .allowsHitTesting(false)
            }
    }
}

struct SelectableListRowModifier: ViewModifier {
    let isSelected: Bool
    let isHovered: Bool
    var cornerRadius: CGFloat = 7
    var namespace: Namespace.ID? = nil
    var selectionID: String? = nil

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        content
            .background {
                if isSelected {
                    let selectedFill = shape
                        .fill(DesignTokens.Brand.accentSoftFill)
                        .overlay {
                            shape.strokeBorder(DesignTokens.Settings.navigationSelectedBorder, lineWidth: 0.5)
                        }
                    if let namespace, let selectionID {
                        selectedFill.matchedGeometryEffect(id: selectionID, in: namespace)
                    } else {
                        selectedFill
                    }
                } else if isHovered {
                    shape.fill(DesignTokens.Settings.navigationHoverFill)
                }
            }
            .contentShape(shape)
    }
}

extension View {
    func opticalPanelSurface(
        radius: CGFloat = DesignTokens.Chrome.panelRadius,
        style: OpticalSurfaceStyle = .readingPanel
    ) -> some View {
        modifier(OpticalPanelSurfaceModifier(radius: radius, style: style))
    }

    func opticalWindowSurface() -> some View {
        modifier(OpticalPanelSurfaceModifier(radius: 0, style: .window))
    }

    func opticalScrollEdgeFade(top: CGFloat = 6, bottom: CGFloat = 14, state: ScrollEdgeFadeState) -> some View {
        modifier(OpticalScrollEdgeFadeModifier(
            topFade: top,
            bottomFade: bottom,
            showTop: state.showTop,
            showBottom: state.showBottom
        ))
    }

    func trackScrollEdgeFade(_ state: Binding<ScrollEdgeFadeState>, threshold: CGFloat = 1) -> some View {
        onScrollGeometryChange(for: ScrollEdgeFadeState.self) { geometry in
            ScrollEdgeFadeState.from(geometry, threshold: threshold)
        } action: { _, next in
            if state.wrappedValue != next {
                state.wrappedValue = next
            }
        }
    }

    func leadingMarginRule(
        width: CGFloat = 1.5,
        leadingPadding: CGFloat = 10,
        verticalInset: CGFloat = 2,
        opacity: Double = 1.0
    ) -> some View {
        modifier(LeadingMarginRuleModifier(
            width: width,
            leadingPadding: leadingPadding,
            verticalInset: verticalInset,
            opacity: opacity
        ))
    }

    func selectableListRow(
        isSelected: Bool,
        isHovered: Bool,
        cornerRadius: CGFloat = 7,
        namespace: Namespace.ID? = nil,
        selectionID: String? = nil
    ) -> some View {
        modifier(SelectableListRowModifier(
            isSelected: isSelected,
            isHovered: isHovered,
            cornerRadius: cornerRadius,
            namespace: namespace,
            selectionID: selectionID
        ))
    }
}
