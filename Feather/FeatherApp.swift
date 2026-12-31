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
@MainActor struct FeatherApp: App {
	@State private var incomingFolder: ExternalFolderOpen?
	@State private var launchFile: LaunchFileLease?
	@State private var folderLease: LaunchFileLease?
	@State private var reselectNotice = false
	@UIApplicationDelegateAdaptor(AppDelegate.self) var appDelegate
	
	let heartbeat = HeartbeatManager.shared
	
	@ObservedObject private var library = LibraryAccess.shared
	private let storage = Storage.shared
	
	var body: some Scene {
		WindowGroup {
			Group {
			if library.ready {
				VariedTabbarView()
				.environment(\.managedObjectContext, storage.context)
				.sheet(item: $incomingFolder, onDismiss: { folderLease = nil }) { incoming in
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
			} else {
				LibraryUnavailableView(access: library, deferredOpen: reselectNotice)
			}
			}
			.onOpenURL(perform: _receiveOpenURL)
			.onChange(of: library.gate.phase) { phase in
				if phase == .ready, let file = launchFile {
					launchFile = nil
					_handleURL(file.url, lease:file)
				} else if case .unavailable = phase, launchFile != nil {
					launchFile = nil; reselectNotice = true
				}
			}
			.alert(NSLocalizedString("Library unavailable",tableName:"StoreStartup",comment:""),
				isPresented: Binding(get:{ library.ready && reselectNotice },set:{ if !$0 { reselectNotice = false } })) {
				Button(.localized("OK")) { reselectNotice = false }
			} message: {
				Text(verbatim:NSLocalizedString("After the library opens, select the original file or link again.",tableName:"StoreStartup",comment:""))
			}
		}
	}

	private func _receiveOpenURL(_ url: URL) {
		if library.ready { _handleURL(url); return }
		// Preserve a single explicit, normal cold-launch Files open in memory.
		// Do not queue credentials, URL actions or work offered after a real failure.
		// No file is copied and no action is taken while the store is unavailable.
		switch library.gate.phase {
		case .closed, .opening:
			let ext = url.pathExtension.lowercased()
			if launchFile == nil, url.isFileURL, (url.host?.isEmpty != false || url.host == "localhost"),
				url.user == nil, url.password == nil, ["app","ipa","tipa","zip"].contains(ext),
				url.query == nil, url.fragment == nil {
				launchFile = LaunchFileLease(url); return
			}
		default: break
		}
		reselectNotice = true
	}

	private func _handleURL(_ url: URL, lease: LaunchFileLease? = nil) {
		guard library.ready else { return }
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
            if incomingFolder == nil { folderLease = lease; incomingFolder = request }
        } else if url.isFileURL {
            ExternalDocumentRouter.route([url], accepted: { selected in
                FR.handlePackageFile(selected) { _ in withExtendedLifetime(lease) {} }
            })
        }
	}
}

/// Holds only an outstanding Files handoff; never encoded or put in the log.
private final class LaunchFileLease: @unchecked Sendable {
	let url: URL
	private let scoped: Bool
	init(_ url: URL) { self.url = url; self.scoped = url.startAccessingSecurityScopedResource() }
	deinit { if scoped { url.stopAccessingSecurityScopedResource() } }
}

class AppDelegate: NSObject, UIApplicationDelegate {
	private var libraryObserver: NSObjectProtocol?
	func application(
		_ application: UIApplication,
		didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil
	) -> Bool {
		#if os(iOS) && !targetEnvironment(macCatalyst)
		InboxProcessingScheduler.shared.register()
		#endif
		// The daemon/inbox can still deliver protected transfers without the library.
		// Delay destructive or database-dependent reconciliation until this exact store opens.
		libraryObserver = NotificationCenter.default.addObserver(forName:LibraryAccess.becameReady, object:nil, queue:.main) { _ in
			MainActor.assumeIsolated {
				guard LibraryAccess.shared.ready else { return }
                // The pinned heartbeat library returns no path until a resolver is provided.
                // Don't eagerly relocate old files when the actual library is unavailable.
                HeartbeatManager.setPairingFileResolver { PrivateMaterialStore.pairingPath() }
                DispatchQueue.global(qos: .utility).async { try? PrivateMaterialStore.prepare() }
				Storage.shared.migrateCertificatePasswords()
				LibraryPayload.recover(Storage.shared)
				DownloadManager.shared.libraryBecameAvailable()
			}
		}
		_createPipeline()
		_createDocumentsDirectories()
		JobCenter.shared.bootstrap()
		LibraryAccess.shared.request(.launch)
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
        if LibraryAccess.shared.ready {
            DispatchQueue.global(qos: .utility).async { try? PrivateMaterialStore.prepare() }
            Storage.shared.migrateCertificatePasswords()
        } else { LibraryAccess.shared.request(.unlock) }
	}
}
