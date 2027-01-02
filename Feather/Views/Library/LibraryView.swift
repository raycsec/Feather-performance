//
//  ContentView.swift
//  Feather
//
//  Created by samara on 10.04.2025.
//

import SwiftUI
import CoreData
import NimbleViews

// MARK: - View
struct LibraryView: View {
	@StateObject var downloadManager = DownloadManager.shared
	@StateObject var updateManager = UpdateManager.shared
	
	@State private var _selectedInfoAppPresenting: AnyApp?
	@State private var _selectedSigningAppPresenting: SigningPresentation?
	@State private var _selectedInstallAppPresenting: AnyApp?
	@State private var _filesPresentation:FilesRoutePresentation?
	@ObservedObject private var _routes = SigningRoutes.shared
	@State private var _followUp: LibraryFollowUp?
	@State private var _routeError = false
	#if targetEnvironment(macCatalyst)
    @State private var _catalystPickerVisible = false
    @State private var _catalystMultiple = false
    #else
    @StateObject private var _archivePicker = LibraryArchivePicker()
    #endif
	@ObservedObject private var _localImport = LibraryFileImport.shared
	@State private var _folderPresenting = false
	@State private var _isDownloadingPresenting = false
	@State private var _alertDownloadString: String = "" // for _isDownloadingPresenting
	@State private var _updateCheckRotation = 0.0
	@State private var _isUpdateCheckCompleteVisible = false
	
	// MARK: Selection State
	@State private var _selectedAppUUIDs: Set<String> = []
	@State private var _editMode: EditMode = .inactive
	
	@State private var _searchText = ""
	@State private var _selectedScope: Scope = .all
	
	
	@Namespace private var _namespace
	
	// horror
	private func filteredAndSortedApps<T>(from apps: FetchedResults<T>) -> [T] where T: NSManagedObject {
		apps.filter {
			_searchText.isEmpty ||
				(($0.value(forKey: "name") as? String)?.localizedCaseInsensitiveContains(_searchText) ?? false)
		}
	}
	
	private var _filteredSignedApps: [Signed] {
		filteredAndSortedApps(from: _signedApps)
	}
	
	private var _filteredImportedApps: [Imported] {
		filteredAndSortedApps(from: _importedApps)
	}
	
	// MARK: Fetch
	@FetchRequest(
		entity: Signed.entity(),
		sortDescriptors: [NSSortDescriptor(keyPath: \Signed.date, ascending: false)],
		animation: .snappy
	) private var _signedApps: FetchedResults<Signed>
	
	@FetchRequest(
		entity: Imported.entity(),
		sortDescriptors: [NSSortDescriptor(keyPath: \Imported.date, ascending: false)],
		animation: .snappy
	) private var _importedApps: FetchedResults<Imported>
	
	@FetchRequest(
		entity: AltSource.entity(),
		sortDescriptors: [NSSortDescriptor(keyPath: \AltSource.name, ascending: true)],
		animation: .snappy
	) private var _sources: FetchedResults<AltSource>
	
	// MARK: Body
	var body: some View {
		NBNavigationView(.localized("Library")) {
			NBListAdaptable {
				if !_routes.records.isEmpty || _routes.unavailable {
					Section(RouteWords.text("Files signing routes")) {
						if _routes.unavailable {
							Button(RouteWords.text("Reload")) { _routes.refresh() }
						}
						ForEach(_routes.records) { route in
							Button {
								_filesPresentation=FilesRoutePresentation(routeID:route.id)
							} label: {
								SigningRouteLabel(route:route)
							}
						}
					}
				}
				if
					!_filteredSignedApps.isEmpty,
					_selectedScope == .all || _selectedScope == .signed
				{
					NBSection(
						.localized("Signed"),
						secondary: _filteredSignedApps.count.description
					) {
						ForEach(_filteredSignedApps, id: \.uuid) { app in
							LibraryCellView(
								app: app,
								selectedInfoAppPresenting: $_selectedInfoAppPresenting,
								selectedSigningAppPresenting: _signingSelection,
								selectedInstallAppPresenting: $_selectedInstallAppPresenting,
								selectedAppUUIDs: $_selectedAppUUIDs
							)
							.compatMatchedTransitionSource(id: app.uuid ?? "", ns: _namespace)
						}
					}
				}
				
				if
					!_filteredImportedApps.isEmpty,
					_selectedScope == .all || _selectedScope == .imported
				{
					NBSection(
						.localized("Imported"),
						secondary: _filteredImportedApps.count.description
					) {
						ForEach(_filteredImportedApps, id: \.uuid) { app in
							LibraryCellView(
								app: app,
								selectedInfoAppPresenting: $_selectedInfoAppPresenting,
								selectedSigningAppPresenting: _signingSelection,
								selectedInstallAppPresenting: $_selectedInstallAppPresenting,
								selectedAppUUIDs: $_selectedAppUUIDs
							)
							.compatMatchedTransitionSource(id: app.uuid ?? "", ns: _namespace)
						}
					}
				}
			}
			.searchable(text: $_searchText, placement: .platform())
			.compatSearchScopes($_selectedScope) {
				ForEach(Scope.allCases, id: \.displayName) { scope in
					Text(scope.displayName).tag(scope)
				}
			}
			.scrollDismissesKeyboard(.interactively)
			.overlay {
				if
					_filteredSignedApps.isEmpty,
					_filteredImportedApps.isEmpty, _routes.records.isEmpty, !_routes.unavailable
				{
					if #available(iOS 17, *) {
						ContentUnavailableView {
							Label(.localized("No Apps"), systemImage: "questionmark.app.fill")
						} description: {
							Text(.localized("Get started by importing your first IPA file."))
						} actions: {
							Menu {
								_importActions()
							} label: {
								NBButton(.localized("Import"), style: .text)
							}
						}
					}
				}
			}
			.toolbar {
				ToolbarItem(placement: .topBarLeading) {
					EditButton()
				}
				
				if _editMode.isEditing {
					NBToolbarButton(
						.localized("Delete"),
						systemImage: "trash",
						isDisabled: _selectedAppUUIDs.isEmpty
					) {
						_bulkDeleteSelectedApps()
					}
				} else {
					ToolbarItem(placement: .topBarTrailing) {
						Button {
							Task {
								await _checkForUpdates()
							}
						} label: {
							Image(systemName: _isUpdateCheckCompleteVisible ? "checkmark.circle.fill" : "arrow.triangle.2.circlepath")
								.rotationEffect(.degrees(_updateCheckRotation))
								.animation(
									updateManager.isChecking
										? .linear(duration: 0.8).repeatForever(autoreverses: false)
										: .default,
									value: _updateCheckRotation
								)
						}
						.disabled(updateManager.isChecking)
						.accessibilityLabel(.localized("Check for Updates"))
					}
					
					NBToolbarMenu(
						systemImage: "plus",
						style: .icon,
						placement: .topBarTrailing
					) {
						_importActions()
					}
				}
			}
			.environment(\.editMode, $_editMode)
			.sheet(item: $_selectedInfoAppPresenting) { app in
				LibraryInfoView(app: app.base)
					.showingJobProgress()
			}
			.sheet(item: $_selectedInstallAppPresenting) { app in
				InstallPreviewView(app: app.base, isSharing: app.archive)
					.showingJobProgress()
					.presentationDetents([.medium, .large])
					.presentationDragIndicator(.visible)
			}
			.sheet(isPresented: $_folderPresenting) { ExternalAppFolderView().showingJobProgress() }
			.sheet(item: $_filesPresentation, onDismiss: _openFollowUp) { item in
				SignFromFilesView(routeID:item.routeID) { _followUp = $0 }.showingJobProgress()
			}
			.fullScreenCover(item: $_selectedSigningAppPresenting, onDismiss: _openFollowUp) { item in
				SigningView(app: item.app.base, routeID:item.routeID) { _followUp = .installSigned($0) }
					.showingJobProgress()
					.compatNavigationTransition(id: item.app.base.uuid ?? "", ns: _namespace)
			}
            .safeAreaInset(edge: .bottom, spacing: 0) {
                if let batch = _localImport.batch { LocalImportFeedback(batch: batch,
                    cancelReading: _localImport.cancelReading, clear: _localImport.clear) }
            }
            #if targetEnvironment(macCatalyst)
            .fileImporter(isPresented: $_catalystPickerVisible, allowedContentTypes: ExternalDocumentRouter.selectionTypes,
                          allowsMultipleSelection: _catalystMultiple) { result in _localImport.receive(result) }
            #else
            .background { LibraryArchivePickerAnchor(owner: _archivePicker)
                .frame(width: 0, height: 0).accessibilityHidden(true) }
            #endif
			.alert(.localized("Import from URL"), isPresented: $_isDownloadingPresenting) {
				TextField(.localized("URL"), text: $_alertDownloadString)
					.textInputAutocapitalization(.never)
					.autocorrectionDisabled()
					.keyboardType(.URL)
				Button(.localized("Cancel"), role: .cancel) {
					_alertDownloadString = ""
				}
				Button(.localized("OK")) {
					guard let url = try? PackageDownloadAddress.manual(_alertDownloadString) else { return }
					_alertDownloadString = ""
					_ = downloadManager.startDownload(from: url, id: "FeatherManualDownload_\(UUID().uuidString)")
				}
				.disabled((try? PackageDownloadAddress.manual(_alertDownloadString)) == nil)
			} message: {
				Text(verbatim:issueText("Paste a direct HTTP or HTTPS download link. A release page is not an app package."))
			}
			.alert(.localized("Library item unavailable"), isPresented: $_routeError) {
				Button(.localized("OK"), role: .cancel) {}
			} message: {
				Text(.localized("This item is no longer available. No other app was selected."))
			}
			.onReceive(NotificationCenter.default.publisher(for:UIApplication.didBecomeActiveNotification)) { _ in _routes.refresh() }
			.onChange(of: _editMode) { mode in
				if mode == .inactive {
					_selectedAppUUIDs.removeAll()
				}
			}
			.onChange(of: updateManager.isChecking) { isChecking in
				_handleUpdateCheckStateChange(isChecking)
			}
		}
	}
}

// MARK: - Extension: View
extension LibraryView {
	/// An imported library selection already has an exact local version: no picker, hash or second import.
	/// Previously signed rows keep their existing explicit re-sign/installation choices.
	private var _signingSelection:Binding<AnyApp?> {
		Binding(get:{ _selectedSigningAppPresenting?.app },set:{ selection in
			guard let selected=selection, selected.base is Imported else {
				_selectedSigningAppPresenting=selection.map {SigningPresentation(app:$0,routeID:nil)}; return
			}
			do {
				guard let id=selected.base.uuid.flatMap(UUID.init(uuidString:)) else { throw RouteProblem.unexpected }
				_selectedSigningAppPresenting=SigningPresentation(app:selected,routeID:try _routes.fromLibrary(id))
			} catch { _routeError=true }
		})
	}

    private func _chooseArchive(multiple: Bool) {
        #if targetEnvironment(macCatalyst)
        _catalystMultiple = multiple
        _catalystPickerVisible = true
        #else
        _archivePicker.open(multiple: multiple)
        #endif
    }

	@ViewBuilder
	private func _importActions() -> some View {
		Button(ExternalAppWords.t("App folder in Files"), systemImage: "folder.badge.plus") {
			_folderPresenting = true
		}
		Button(.localized("Sign from Files"), systemImage: "signature") {
			_filesPresentation=FilesRoutePresentation(routeID:nil)
		}
        Button(.localized("Import from Files"), systemImage: "folder") {
            _chooseArchive(multiple: false)
        }.disabled(_localImport.busy)
        Button(NSLocalizedString("document.selectMultiple", tableName: "ExternalDocuments", comment: ""), systemImage: "checklist") {
            _chooseArchive(multiple: true)
        }.disabled(_localImport.busy)
		Button(.localized("Import from URL"), systemImage: "globe") {
			_isDownloadingPresenting = true
		}
	}
}

// Consume only an exact, committed result after the preceding sheet has actually dismissed.
extension LibraryView {
	@MainActor
	private func _openFollowUp() {
		guard let next = _followUp else { return }
		_followUp = nil
		do {
			let target=try next.target()
			if let route=target.signRoute {
				_selectedSigningAppPresenting=SigningPresentation(app:target.app,routeID:route)
			} else { _selectedInstallAppPresenting=target.app }
		} catch {
			_routeError = true
		}
	}
}

// MARK: - Extension: Bulk Delete
extension LibraryView {
	private func _bulkDeleteSelectedApps() {
		let selectedApps = _getAllApps().filter { app in
			guard let uuid = app.uuid else { return false }
			return _selectedAppUUIDs.contains(uuid)
		}
		
		for app in selectedApps {
			Storage.shared.deleteApp(for: app)
		}
		
		_selectedAppUUIDs.removeAll()
		
		// _editMode = .inactive
	}
	
	private func _getAllApps() -> [AppInfoPresentable] {
		var allApps: [AppInfoPresentable] = []
		
		if _selectedScope == .all || _selectedScope == .signed {
			allApps.append(contentsOf: _filteredSignedApps)
		}
		
		if _selectedScope == .all || _selectedScope == .imported {
			allApps.append(contentsOf: _filteredImportedApps)
		}
		
		return allApps
	}
	
	private func _checkForUpdates() async {
		let localApps = _signedApps.map { $0 as AppInfoPresentable } + _importedApps.map { $0 as AppInfoPresentable }
		await updateManager.checkForUpdates(
			sources: Array(_sources),
			localApps: localApps
		)
	}
	
	private func _handleUpdateCheckStateChange(_ isChecking: Bool) {
		if isChecking {
			_isUpdateCheckCompleteVisible = false
			_updateCheckRotation = 0
			withAnimation(.linear(duration: 0.8).repeatForever(autoreverses: false)) {
				_updateCheckRotation = 360
			}
		} else {
			withAnimation(.none) {
				_updateCheckRotation = 0
			}
			
			_isUpdateCheckCompleteVisible = true
			Task { @MainActor in
				try? await Task.sleep(nanoseconds: 900_000_000)
				if !updateManager.isChecking {
					_isUpdateCheckCompleteVisible = false
				}
			}
		}
	}
}

// MARK: - Extension: View (Sort)
extension LibraryView {
	enum Scope: CaseIterable {
		case all
		case signed
		case imported
		
		var displayName: String {
			switch self {
			case .all: return .localized("All")
			case .signed: return .localized("Signed")
			case .imported: return .localized("Imported")
			}
		}
	}
}
