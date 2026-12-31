//
//  Storage+Sources.swift
//  Feather
//
//  Created by samara on 12.04.2025.
//

import CoreData
import AltSourceKit
import OSLog
import UIKit.UIImpactFeedbackGenerator

// MARK: - Class extension: Sources
extension Storage {
	/// Retrieve sources in an array, we don't normally need this in swiftUI but we have it for the copy sources action
	func getSources() -> [AltSource] {
		let request: NSFetchRequest<AltSource> = AltSource.fetchRequest()
		return (try? context.fetch(request)) ?? []
	}
	
	func addSource(
		_ url: URL,
		name: String? = "Unknown",
		identifier: String,
		iconURL: URL? = nil,
		deferSave: Bool = false,
		completion: @escaping (Error?) -> Void
	) {
		if sourceExists(identifier) {
			completion(nil)
			Logger.misc.debug("Ignoring existing repository metadata.")
			return
		}
		
		let generator = UIImpactFeedbackGenerator(style: .light)
		
		let new = AltSource(context: context)
		new.name = name
		new.date = Date()
		new.identifier = identifier
		new.sourceURL = url
		new.iconURL = iconURL
		
		do {
			if !deferSave {
				try context.save()
				generator.impactOccurred()
			}
			completion(nil)
		} catch {
			completion(error)
		}
	}
	
	func addSource(
		_ url: URL,
		repository: ASRepository,
		id: String = "",
		deferSave: Bool = false,
		completion: @escaping (Error?) -> Void
	) {
		addSource(
			url,
			name: repository.name,
			identifier: !id.isEmpty
				? id
				: (repository.id ?? url.absoluteString),
			iconURL: repository.currentIconURL,
			deferSave: deferSave,
			completion: completion
		)
	}

	/// Isolated transaction: never save or roll back pending edits in the UI context.
	/// Iterate in user order and deduplicate both stable identity and source URL.
	@MainActor
	func commitImportedSources(_ rows: [(url: URL, value: ASRepository)]) throws {
		let transaction = NSManagedObjectContext(concurrencyType: .mainQueueConcurrencyType)
		transaction.persistentStoreCoordinator = container.persistentStoreCoordinator
		transaction.undoManager = nil
		var seen = Set<String>()
		do {
			for (url, repo) in rows {
				try Task.checkCancellation()
				let candidate = repo.id?.trimmingCharacters(in: .whitespacesAndNewlines)
				let id = candidate.flatMap { $0.isEmpty ? nil : $0 } ?? url.absoluteString
				guard seen.insert(id).inserted else { continue }
				let query: NSFetchRequest<AltSource> = AltSource.fetchRequest()
				query.predicate = NSPredicate(format: "identifier == %@ OR sourceURL == %@", id, url as NSURL)
				query.fetchLimit = 1
				guard try transaction.count(for: query) == 0 else { continue }
				let source = AltSource(context: transaction)
				source.name = repo.name
				source.date = Date()
				source.identifier = id
				source.sourceURL = url
				source.iconURL = repo.currentIconURL
			}
			try Task.checkCancellation()
			if transaction.hasChanges { try transaction.save(); UIImpactFeedbackGenerator(style: .light).impactOccurred() }
		} catch { transaction.rollback(); throw error }
	}

	func deleteSource(for source: AltSource) {
		context.delete(source)
		saveContext()
	}

	func sourceExists(_ identifier: String) -> Bool {
		let fetchRequest: NSFetchRequest<AltSource> = AltSource.fetchRequest()
		fetchRequest.predicate = NSPredicate(format: "identifier == %@", identifier)

		do {
			let count = try context.count(for: fetchRequest)
			return count > 0
		} catch {
			Logger.misc.error("Repository lookup failed.")
			return false
		}
	}
}
