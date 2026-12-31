//
//  FeatherApp.swift
//  Feather
//
//  Created by samara on 10.04.2025.
//

import SwiftUI
import Nuke
import IDeviceSwift
import OSLog

@main
struct FeatherApp: App {
	@State private var incomingFolder: ExternalFolderOpen?
	@UIApplicationDelegateAdaptor(AppDelegate.self) var appDelegate
	
	let heartbeat = HeartbeatManager.shared
	
	let storage = Storage.shared
	
	var body: some Scene {
		WindowGroup {
			VariedTabbarView()
				.environment(\.managedObjectContext, storage.context)
				.onOpenURL(perform: _handleURL)
				.sheet(item: $incomingFolder) { incoming in
					ExternalAppFolderView(initialURL: incoming.url)
						.environment(\.managedObjectContext, storage.context)
						.showingJobProgress()
				}
				.showingJobProgress()
				.onReceive(NotificationCenter.default.publisher(for: .heartbeatInvalidHost)) { _ in
					DispatchQueue.main.async {
						UIAlertController.showAlertWithOk(
							title: "InvalidHostID",
							message: .localized("Your pairing file is invalid and is incompatible with your device, please import a valid pairing file.")
						)
					}
				}
				// dear god help me
				.onAppear {
					if let style = UIUserInterfaceStyle(rawValue: UserDefaults.standard.integer(forKey: "Feather.userInterfaceStyle")) {
						UIApplication.topViewController()?.view.window?.overrideUserInterfaceStyle = style
					}

					UIApplication.topViewController()?.view.window?.tintColor = UIColor(Color(hex: UserDefaults.standard.string(forKey: "Feather.userTintColor") ?? "#848ef9"))
				}
		}
	}
	
	private func _handleURL(_ url: URL) {
		if url.scheme == "feather" {
			if url.host == "import-certificate" {
				UIAlertController.showAlertWithOk(title: .localized("Certificates"),
					message: issueText("For your privacy, select the certificate and profile in Settings → Certificates → New Certificate. Do not put keys or passwords in URLs."))
				return
			}
			if url.host == "export-certificate" {
				guard
					let components = URLComponents(url: url, resolvingAgainstBaseURL: false)
				else {
					return
				}
				
				let queryItems = components.queryItems?.reduce(into: [String: String]()) { $0[$1.name.lowercased()] = $1.value } ?? [:]
				guard let callbackTemplate = queryItems["callback_template"]?.removingPercentEncoding else { return }
				
				FR.exportCertificateAndOpenUrl(using: callbackTemplate)
			}
			/// feather://source/<url>
			if let fullPath = url.validatedScheme(after: "/source/") {
				FR.handleSource(fullPath) { }
			}
			/// feather://install/<url.ipa>
			if
				let fullPath = url.validatedScheme(after: "/install/"),
				let downloadURL = URL(string: fullPath)
			{
				UIAlertController.showAlertWithCancel(
					title: .localized("Install"),
					message: .localized("Do you want to download and install this file?") + "\n\n\(downloadURL)",
					actions: [
						UIAlertAction(title: .localized("Install"), style: .default) { _ in
							_ = DownloadManager.shared.startDownload(from: downloadURL)
						}
					]
				)
			}
        } else if let request = ExternalFolderOpen(url) {
            // Don't replace an already-open review or start an import/sign/install.
            if incomingFolder == nil { incomingFolder = request }
        } else if url.isFileURL {
            ExternalDocumentRouter.route([url], accepted: { selected in
                FR.handlePackageFile(selected) { _ in }
            })
        }
	}
}

class AppDelegate: NSObject, UIApplicationDelegate {
	func application(
		_ application: UIApplication,
		didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil
	) -> Bool {
		#if os(iOS) && !targetEnvironment(macCatalyst)
		InboxProcessingScheduler.shared.register()
		#endif
		HeartbeatManager.setPairingFileResolver { PrivateMaterialStore.pairingPath() }
		DispatchQueue.global(qos: .utility).async { try? PrivateMaterialStore.prepare() }
		Storage.shared.migrateCertificatePasswords()
		_createPipeline()
		_createDocumentsDirectories()
		JobCenter.shared.bootstrap()
		LibraryPayload.recover(Storage.shared)
		_ = DownloadManager.shared // Reattach OS transfers and recover received archives independent of the selected tab.
		JobPaceStore.shared.start()
		#if os(iOS) && canImport(ActivityKit) && !targetEnvironment(macCatalyst)
		if #available(iOS 16.1, *) { JobLiveActivity.shared.start() }
		#endif
		return true
	}
	
	private func _createPipeline() {
		DataLoader.sharedUrlCache.diskCapacity = 0
		
		let pipeline = ImagePipeline {
			let dataLoader: DataLoader = {
				let config = URLSessionConfiguration.default
				config.urlCache = nil
				return DataLoader(configuration: config)
			}()
			let dataCache = try? DataCache(name: (Bundle.main.bundleIdentifier ?? "Feather") + ".datacache") // disk cache
			let imageCache = Nuke.ImageCache() // memory cache
			dataCache?.sizeLimit = NetworkImageBudget.limit
			imageCache.costLimit = 100 * 1024 * 1024
			$0.dataCache = dataCache
			$0.imageCache = imageCache
			$0.dataLoader = dataLoader
			$0.dataCachePolicy = .automatic
			$0.isStoringPreviewsInMemoryCache = false
		}
		
		ImagePipeline.shared = pipeline
	}
	
	private func _createDocumentsDirectories() {
		let fileManager = FileManager.default

		let directories: [URL] = [
			fileManager.archives,
			fileManager.signed,
			fileManager.unsigned
		]
		
		for url in directories {
			try? fileManager.createDirectoryIfNeeded(at: url)
		}
	}
	
	func applicationProtectedDataDidBecomeAvailable(_ application: UIApplication) {
		DispatchQueue.global(qos: .utility).async { try? PrivateMaterialStore.prepare() }
		Storage.shared.migrateCertificatePasswords()
	}
}
