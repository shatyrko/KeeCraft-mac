#if os(macOS)
import SwiftUI

/// The padlock of the unlock page and of the doors, which take over from each other in place.
enum MacPadlock {
    static let side: CGFloat = 76
    static let lineWidth: CGFloat = 4
    static let openAngle = -24 * CGFloat.pi / 180

    /// Round its middle, y up.
    static var body: CGPath {
        CGPath(roundedRect: CGRect(x: -15, y: -17, width: 30, height: 22), cornerWidth: 5, cornerHeight: 5, transform: nil)
    }

    /// Round the foot of its right leg, where it turns.
    static let hinge = CGPoint(x: 8.5, y: 4)
    static var shackle: CGPath {
        let path = CGMutablePath()
        path.move(to: CGPoint(x: -17, y: 0))
        path.addLine(to: CGPoint(x: -17, y: 5))
        path.addArc(center: CGPoint(x: -8.5, y: 5), radius: 8.5, startAngle: .pi, endAngle: 0, clockwise: true)
        path.addLine(to: .zero)
        return path
    }
}

/// The big padlock that unlocks: grey until there is something to unlock with, then green. It stays
/// shut until the database is open: the doors open it.
struct MacUnlockPadlockButton: View {
    let isReady: Bool
    /// The key is being checked.
    let isWorking: Bool
    let action: () -> Void
    @State private var isHovering = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var isGreen: Bool { isReady || isWorking }

    var body: some View {
        Button(action: action) {
            padlock
                .phaseAnimator([1, 0.45], trigger: isWorking) { view, opacity in
                    view.opacity(isWorking && reduceMotion == false ? opacity : 1)
                } animation: { _ in .easeInOut(duration: 0.4) }
                .frame(width: MacPadlock.side, height: MacPadlock.side)
                .background { Circle().fill(isGreen ? AnyShapeStyle(Color.green) : AnyShapeStyle(Color.primary.opacity(0.07))) }
                .shadow(color: .green.opacity(isGreen ? (isHovering ? 0.5 : 0.25) : 0), radius: isHovering ? 14 : 9, y: 4)
                .contentShape(Circle())
        }
        .buttonStyle(MacPressedScaleStyle())
        .disabled(isReady == false)
        .onHover { isHovering = $0 }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: isGreen)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: isHovering)
        .accessibilityLabel(Text("Unlock Database"))
        .accessibilityIdentifier("unlock.button")
        .macHelp(String(localized: "Unlock Database"))
    }

    private var padlock: some View {
        Canvas { context, size in
            context.translateBy(x: size.width / 2, y: size.height / 2)
            context.scaleBy(x: 1, y: -1)
            let style: GraphicsContext.Shading = isGreen ? .color(.white) : .style(.secondary)
            var top = context
            top.translateBy(x: MacPadlock.hinge.x, y: MacPadlock.hinge.y)
            top.stroke(Path(MacPadlock.shackle), with: style, style: StrokeStyle(lineWidth: MacPadlock.lineWidth, lineCap: .butt, lineJoin: .round))
            context.fill(Path(MacPadlock.body), with: style)
        }
    }
}

private struct MacPressedScaleStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.scaleEffect(configuration.isPressed ? 0.94 : 1)
    }
}
#endif
