import SwiftUI
import NimbleExtensions
import NimbleViews

struct InstallationView: View {
	@AppStorage("Feather.installationMethod") private var installationMethod = 0

	var body: some View {
		NBList(.localized("Installation")) {
			Section {
				Picker(.localized("Installation Type"), systemImage: "arrow.down.app", selection: $installationMethod) {
					Text(.localized("Local HTTPS")).tag(0)
					Text(.localized("Paired device")).tag(1)
				}
			} footer: {
				Text(.localized("Local HTTPS hands the package to iOS over loopback. Paired installation uses an authorized pairing record for your own device. iOS verifies the application in either case."))
			}
			if installationMethod == 0 {
				ServerView()
			} else if installationMethod == 1 {
				TunnelView()
			}
		}
		.animation(.default, value: installationMethod)
	}
}
