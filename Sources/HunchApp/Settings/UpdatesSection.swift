import HunchCore
import SwiftUI

/// Settings → General → Updates.
struct UpdatesSection: View {
    @State private var controller = UpdateController.shared

    var body: some View {
        Section {
            LabeledContent {
                Button("Check for Updates\u{2026}") { controller.checkFromMenu() }
            } label: {
                Text("Version \(controller.currentVersion.description)")
                if let p = controller.pending { Text("\(p.title) is available.") }
            }
            .searchAnchor("general.updates")
            Toggle(isOn: Binding(get: { controller.automaticChecks }, set: { controller.automaticChecks = $0 })) {
                SettingLabel("Check for updates automatically", info: UpdatesSection.info)
            }
            .searchAnchor("general.automaticUpdates")
        } header: {
            Text("Updates")
        }
    }

    static let info = "Once a day Hunch asks GitHub for its newest release and says when one is ready. "
        + "The request carries nothing about you or your writing. Installing always waits for your click."
}
