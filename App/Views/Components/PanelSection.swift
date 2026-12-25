import SwiftUI

struct PanelSection<HeaderAccessory: View, Content: View>: View {
    let title: LocalizedStringKey
    let headerAccessory: HeaderAccessory
    let content: Content

    init(
        _ title: LocalizedStringKey,
        @ViewBuilder content: () -> Content
    ) where HeaderAccessory == EmptyView {
        self.title = title
        self.headerAccessory = EmptyView()
        self.content = content()
    }

    init(
        _ title: LocalizedStringKey,
        @ViewBuilder headerAccessory: () -> HeaderAccessory,
        @ViewBuilder content: () -> Content
    ) {
        self.title = title
        self.headerAccessory = headerAccessory()
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Text(title)
                    .font(.headline)
                    .accessibilityAddTraits(.isHeader)

                Spacer(minLength: 0)

                headerAccessory
            }

            content
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(10)
                .background(Color.primary.opacity(0.07), in: RoundedRectangle(cornerRadius: 8))
        }
    }
}

struct PanelKeyValueRow: View {
    let label: LocalizedStringKey
    let value: String
    var valueColor: Color = .primary
    var usesMonospacedDigits = false

    var body: some View {
        GridRow {
            Text(label)
                .font(.callout)
                .foregroundStyle(.secondary)
            valueText
                .font(.callout)
                .foregroundStyle(valueColor)
                .frame(maxWidth: .infinity, alignment: .trailing)
                .multilineTextAlignment(.trailing)
                .lineLimit(2)
                .truncationMode(.middle)
                .textSelection(.enabled)
                .help(value)
        }
    }

    @ViewBuilder
    private var valueText: some View {
        if usesMonospacedDigits {
            Text(value)
                .monospacedDigit()
        } else {
            Text(value)
        }
    }
}

struct InsetPanelDivider: View {
    var body: some View {
        Divider()
            .padding(.horizontal, 14)
    }
}
