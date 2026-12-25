import SwiftUI

/// Modern unified warning/error banner for standalone diagnostic tool windows.
struct ToolAlertBanner: View {
    enum Style {
        case warning
        case error

        var tint: Color {
            switch self {
            case .warning: .orange
            case .error: .red
            }
        }

        var icon: String {
            switch self {
            case .warning: "exclamationmark.triangle.fill"
            case .error: "xmark.circle.fill"
            }
        }
    }

    let style: Style
    let messages: [String]

    init(style: Style, message: String) {
        self.style = style
        self.messages = [message]
    }

    init(style: Style, messages: [String]) {
        self.style = style
        self.messages = messages
    }

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: style.icon)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(style.tint)
                .padding(.top, 1)
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 4) {
                ForEach(Array(messages.enumerated()), id: \.offset) { _, message in
                    Text(message)
                        .font(.callout)
                        .foregroundStyle(.primary.opacity(0.88))
                        .fixedSize(horizontal: false, vertical: true)
                        .textSelection(.enabled)
                }
            }

            Spacer(minLength: 0)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(style.tint.opacity(0.09), in: RoundedRectangle(cornerRadius: 10))
        .overlay {
            RoundedRectangle(cornerRadius: 10)
                .strokeBorder(style.tint.opacity(0.28), lineWidth: 0.5)
        }
    }
}
