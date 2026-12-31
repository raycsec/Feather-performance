//
//  Storage+Signed.swift
//  Feather
//
//  Created by samara on 17.04.2025.
//

import CoreData
import UIKit.UIImpactFeedbackGenerator

// MARK: - Class extension: Signed Apps
extension Storage {
	func addSigned(
		uuid: String,
		source: URL? = nil,
		certificate: CertificatePair? = nil,
		
		appName: String? = nil,
		appIdentifier: String? = nil,
		appVersion: String? = nil,
		appIcon: String? = nil,
		
		completion: @escaping (Error?) -> Void
	) {
		let generator = UIImpactFeedbackGenerator(style: .light)
		
		do {
			try withLiveCertificate(certificate) {
				let new = Signed(context: context)
				new.uuid = uuid; new.source = source; new.date = Date(); new.certificate = certificate
				new.identifier = appIdentifier; new.name = appName; new.icon = appIcon; new.version = appVersion
				do { try context.save() } catch { context.delete(new); throw error }
			}
		} catch { completion(error); return }
		generator.impactOccurred()
		completion(nil)
	}
}
