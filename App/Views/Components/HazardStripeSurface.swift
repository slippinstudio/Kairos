import SwiftUI

/// Subtle industrial 45-degree diagonal stripe surface used by Scheme-1 tool controls.
struct HazardStripeBackground: View {
    var isHovered = false
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30.0, paused: !isHovered || reduceMotion)) { timeline in
            Canvas { context, size in
                let period: CGFloat = 14
                let stripeWidth: CGFloat = 7
                let phase: CGFloat = (isHovered && !reduceMotion)
                    ? CGFloat(timeline.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 1.0)) * period
                    : 0

                let stripeColor: Color = colorScheme == .dark
                    ? Color(red: 0.98, green: 0.75, blue: 0.14).opacity(0.16)
                    : Color(red: 0.96, green: 0.62, blue: 0.04).opacity(0.15)
                let baseColor: Color = colorScheme == .dark
                    ? Color.black.opacity(0.24)
                    : Color.primary.opacity(0.03)

                context.fill(Path(CGRect(origin: .zero, size: size)), with: .color(baseColor))

                let span = size.width + size.height + period * 2
                var path = Path()
                var x = -size.height - period + phase
                while x < span {
                    path.move(to: CGPoint(x: x, y: size.height))
                    path.addLine(to: CGPoint(x: x + size.height, y: 0))
                    path.addLine(to: CGPoint(x: x + size.height + stripeWidth, y: 0))
                    path.addLine(to: CGPoint(x: x + stripeWidth, y: size.height))
                    path.closeSubpath()
                    x += period
                }
                context.fill(path, with: .color(stripeColor))
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// Scheme-1 industrial stripe capsule button with return-keycap hint.
struct HazardActionButton: View {
    let title: LocalizedStringKey
    var showsReturnKeycap = true
    var isDisabled = false
    let action: () -> Void

    @State private var isHovered = false
    @Environment(\.colorScheme) private var colorScheme

    private var inkColor: Color {
        colorScheme == .dark
            ? Color(red: 0.99, green: 0.90, blue: 0.54)
            : Color(red: 0.57, green: 0.25, blue: 0.05)
    }

    private var borderColor: Color {
        if isDisabled {
            return Color.primary.opacity(0.12)
        }
        return colorScheme == .dark
            ? Color(red: 0.98, green: 0.75, blue: 0.14).opacity(isHovered ? 0.65 : 0.34)
            : Color(red: 0.96, green: 0.62, blue: 0.04).opacity(isHovered ? 0.68 : 0.38)
    }

    var body: some View {
        let baseButton = Button(action: action) {
            HStack(spacing: 5) {
                Text(title)
                    .font(.system(size: 12.5, weight: .semibold))
                if showsReturnKeycap {
                    Text("↵")
                        .font(.system(size: 10, weight: .semibold, design: .monospaced))
                        .padding(.horizontal, 4)
                        .padding(.vertical, 1)
                        .background(inkColor.opacity(0.12), in: RoundedRectangle(cornerRadius: 4))
                }
            }
            .foregroundStyle(isDisabled ? AnyShapeStyle(.tertiary) : AnyShapeStyle(inkColor))
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background {
                if !isDisabled {
                    HazardStripeBackground(isHovered: isHovered)
                } else {
                    Color.primary.opacity(0.05)
                }
            }
            .clipShape(Capsule())
            .overlay {
                Capsule()
                    .strokeBorder(borderColor, lineWidth: 1)
            }
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .disabled(isDisabled)
        .onHover { isHovered = $0 }

        if showsReturnKeycap {
            baseButton.keyboardShortcut(.defaultAction)
        } else {
            baseButton
        }
    }
}
