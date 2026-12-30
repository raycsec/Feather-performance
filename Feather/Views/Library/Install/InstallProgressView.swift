//
//  InstallProgressView.swift
//  Feather
//
//  Created by samara on 23.04.2025.
//

import SwiftUI
import IDeviceSwift

struct InstallProgressView: View {
	var app: AppInfoPresentable
	@ObservedObject var viewModel: InstallerStatusViewModel

	var body: some View {
		// The global task banner is the sole measured progress indicator. A
		// stage-weighted pie on this icon could imply invented install progress.
		FRAppIconView(app: app)
			.frame(width: 54, height: 54)
			.accessibilityHidden(true)
	}
}
