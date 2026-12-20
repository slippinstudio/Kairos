import SwiftUI

@MainActor
final class PopoverExitHandler {
    private var registration: (id: UUID, action: () -> Void)?

    func register(id: UUID, action: @escaping () -> Void) {
        registration = (id, action)
    }

    func unregister(id: UUID) {
        if registration?.id == id {
            registration = nil
        }
    }

    func handleExit() -> Bool {
        guard let registration else { return false }
        registration.action()
        return true
    }
}

private struct PopoverExitHandlerKey: EnvironmentKey {
    static let defaultValue: PopoverExitHandler? = nil
}

extension EnvironmentValues {
    var popoverExitHandler: PopoverExitHandler? {
        get { self[PopoverExitHandlerKey.self] }
        set { self[PopoverExitHandlerKey.self] = newValue }
    }
}

/// Measures fixed header and scrollable content without placing the scroller inside content margins.
struct PopoverDetailPage<Header: View, Content: View>: View {
    @Environment(\.popoverExitHandler) private var exitHandler

    let width: CGFloat
    let maximumHeight: CGFloat
    var allowsBack: Bool = true
    var onBack: (() -> Void)? = nil
    let onSizeChange: (CGSize) -> Void
    @ViewBuilder let header: () -> Header
    @ViewBuilder let content: () -> Content

    @State private var headerSize: CGSize?
    @State private var contentSize: CGSize?
    @State private var exitRegistrationID = UUID()

    private var headerHeight: CGFloat { headerSize?.height ?? SheetHeader.height }
    private var availableContentHeight: CGFloat {
        max(0, maximumHeight - headerHeight - DesignSystem.Spacing.standard)
    }
    private var measuredContentHeight: CGFloat? {
        guard let contentSize, abs(contentSize.width - width) < 0.5 else { return nil }
        return contentSize.height
    }
    private var viewportHeight: CGFloat {
        min(measuredContentHeight ?? availableContentHeight, availableContentHeight)
    }
    private var pageHeight: CGFloat { headerHeight + viewportHeight + DesignSystem.Spacing.standard }
    private var measuredPageSize: CGSize? {
        guard let headerSize, abs(headerSize.width - width) < 0.5,
              measuredContentHeight != nil else { return nil }
        return CGSize(width: width, height: pageHeight)
    }

    var body: some View {
        VStack(spacing: 0) {
            header()
                .frame(maxWidth: .infinity)
                .fixedSize(horizontal: false, vertical: true)
                .onGeometryChange(for: CGSize.self) { $0.size } action: { headerSize = $0 }

            KairosScrollView {
                content()
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)
                    .onGeometryChange(for: CGSize.self) { $0.size } action: { contentSize = $0 }
            }
            .defaultScrollAnchor(.top)
            .frame(height: viewportHeight)
        }
        .padding(.bottom, DesignSystem.Spacing.standard)
        .frame(width: width, height: pageHeight, alignment: .top)
        .onChange(of: measuredPageSize, initial: true) { _, size in
            // Wait for both measurements rather than resizing through an estimated result height.
            if let size { onSizeChange(size) }
        }
        .onAppear {
            syncExitHandler()
        }
        .onChange(of: allowsBack) { _, _ in
            syncExitHandler()
        }
        .onDisappear {
            exitHandler?.unregister(id: exitRegistrationID)
        }
        .onExitCommand {
            if let onBack {
                if allowsBack { onBack() }
            }
        }
    }

    private func syncExitHandler() {
        guard let onBack else {
            exitHandler?.unregister(id: exitRegistrationID)
            return
        }
        exitHandler?.register(id: exitRegistrationID) {
            if allowsBack { onBack() }
        }
    }
}
