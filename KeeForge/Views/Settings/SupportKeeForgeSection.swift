import SwiftUI

/// Names the project this app is based on. The tip jar and the sponsor link of
/// KeeForge are not shown: this version must not collect money in its name.
struct SupportKeeForgeSection: View {
    var body: some View {
        Section {
            if let url = URL(string: ProjectLinks.original) {
                Link("Original Project: KeeForge", destination: url)
            }
        } footer: {
            Text(verbatim: ProjectLinks.about)
        }
    }
}
