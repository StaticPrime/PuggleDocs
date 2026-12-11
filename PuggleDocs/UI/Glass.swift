import AppKit
import SwiftUI

/// PuggleDocs's glass: Liquid Glass on macOS 26 and later, and frosted glass (a system material with a lit edge) before
/// that. It's for what floats over the window and its controls; the pages and what's written beside them stay on solid
/// surfaces, to be read. With Reduce Transparency on, the system makes it all solid.
enum GlassLook {
    /// Whether this is Liquid Glass. `-PDFrostedGlass YES` shows a debug build as earlier versions of macOS do.
    static var isLiquid: Bool {
        #if DEBUG
        if UserDefaults.standard.bool(forKey: "PDFrostedGlass") { return false }
        #endif
        if #available(macOS 26.0, *) { return true }
        return false
    }
}

extension View {
    /// A pane of glass behind a control or a floating note, in a shape. `tint` colors it, and `interactive` glass
    /// answers the pointer where it's Liquid Glass. A window that isn't in front loses Liquid Glass's tint, so nothing
    /// that has to be read counts on it: give that a fill of its own over the glass.
    @ViewBuilder func glass(in shape: some InsettableShape, tint: Color? = nil, interactive: Bool = false) -> some View {
        if #available(macOS 26.0, *), GlassLook.isLiquid {
            glassEffect(.regular.tint(tint).interactive(interactive), in: shape)
        } else {
            background {
                ZStack {
                    shape.fill(.regularMaterial)
                    if let tint { shape.fill(tint.opacity(0.85)) }
                    shape.strokeBorder(.white.opacity(0.3), lineWidth: 0.5)
                }
                .compositingGroup()
                .shadow(color: .black.opacity(0.12), radius: 5, y: 1.5)
            }
        }
    }

    /// A note across the window under the toolbar, floating on its glass. It keeps its color whether or not the window
    /// is in front.
    func glassBanner(_ color: Color) -> some View {
        let shape = RoundedRectangle(cornerRadius: 14, style: .continuous)
        return background(shape.fill(color.opacity(0.9)))
            .glass(in: shape, tint: color)
            .padding(.horizontal, 12)
            .padding(.bottom, 6)
    }

    /// A card that floats over the pages with something to read or type into: glass at its edges, and nearly white, so
    /// it reads over whatever is behind it.
    func glassCard(cornerRadius: CGFloat) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        return background(shape.fill(Color.white.opacity(0.85)))
            .glass(in: shape)
            .background(shape.fill(Color.white.opacity(0.5)).shadow(color: .black.opacity(0.22), radius: 6, y: 2))
    }
}

/// What a document window is made of: what's behind it shows through, softened, under a wash of PuggleDocs's own color.
struct WindowBackdrop: View {
    @Environment(\.accessibilityReduceTransparency) private var reducesTransparency

    var body: some View {
        if reducesTransparency {
            Color(nsColor: Theme.canvas)
        } else {
            BehindWindowBlur().overlay(Color(nsColor: Theme.canvas).opacity(0.55))
        }
    }

    /// The backdrop for a window laid out with AppKit, to lie under everything else in it.
    static func makeView() -> NSView {
        let view = NSHostingView(rootView: WindowBackdrop())
        view.sizingOptions = []
        view.safeAreaRegions = []
        return view
    }
}

private struct BehindWindowBlur: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = .sidebar
        view.blendingMode = .behindWindow
        view.state = .followsWindowActiveState
        return view
    }

    func updateNSView(_ view: NSVisualEffectView, context: Context) {}
}

/// The solid, rounded panel the ruler and pages (or a PDF) sit on, floating on the window's glass.
final class DocumentPanel: NSView {
    /// How far it keeps from the window's edges.
    static let margin: CGFloat = 8
    private static let cornerRadius: CGFloat = 12

    /// What's on the panel goes in this, which clips it to the panel's corners.
    let content = NSView()

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        layer?.shadowColor = NSColor.black.cgColor
        layer?.shadowOpacity = 0.1
        layer?.shadowRadius = 5
        layer?.shadowOffset = CGSize(width: 0, height: -2)
        content.wantsLayer = true
        content.layer?.backgroundColor = Theme.canvas.cgColor
        content.layer?.borderColor = NSColor(white: 0, alpha: 0.09).cgColor
        content.layer?.borderWidth = 0.5
        content.layer?.cornerRadius = Self.cornerRadius
        content.layer?.cornerCurve = .continuous
        content.layer?.masksToBounds = true
        content.translatesAutoresizingMaskIntoConstraints = false
        addSubview(content)
        NSLayoutConstraint.activate([
            content.topAnchor.constraint(equalTo: topAnchor),
            content.leadingAnchor.constraint(equalTo: leadingAnchor),
            content.trailingAnchor.constraint(equalTo: trailingAnchor),
            content.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func layout() {
        super.layout()
        layer?.shadowPath = CGPath(roundedRect: bounds, cornerWidth: Self.cornerRadius, cornerHeight: Self.cornerRadius, transform: nil)
    }
}
