import SwiftUI

struct PopoverNavigationBar: View {
    @Environment(WindowCoordinator.self) private var coordinator

    private var selectedSegment: Binding<Int> {
        Binding(
            get: { [0, 6, 1].contains(coordinator.selectedTab) ? coordinator.selectedTab : 0 },
            set: { coordinator.selectedTab = $0 }
        )
    }

    var body: some View {
        VStack(spacing: 0) {
            Picker("", selection: selectedSegment) {
                Text("应用控制").tag(0)
                Text("DNS 控制").tag(6)
                Text("网络工具").tag(1)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(maxWidth: .infinity)
            .padding(.horizontal, 14)
            .padding(.vertical, 8)

            InsetPanelDivider()
        }
    }
}
