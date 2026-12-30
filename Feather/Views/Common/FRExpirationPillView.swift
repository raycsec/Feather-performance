import SwiftUI

/// The Button owns its native style. Do not paint a simulated App Store control
/// or replace an action name with a date that VoiceOver cannot identify.
struct LibraryActionLabel: View {
    let title: String
    let revoked: Bool
    let expiration: Date.ExpirationInfo?

    var body: some View {
        VStack(spacing: 2) {
            Text(title).font(.subheadline.weight(.semibold))
            if revoked {
                Label(.localized("Revoked"), systemImage: "exclamationmark.triangle")
                    .font(.caption).foregroundStyle(.secondary)
            } else if let expiration {
                Text(expiration.formatted).font(.caption).foregroundStyle(.secondary)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityElement(children: .combine)
    }
}
