// Library hints only; a marker is never an installation/authorization decision.
import Foundation

enum ImportInspection {
    static let markerName = "Feather-signature-candidate-v1"
    enum Failure: LocalizedError {
        case invalidPayload, missingApp, multipleApps, unreadableInfo, missingExecutable
        var errorDescription: String? { NSLocalizedString("The package must contain exactly one readable application in Payload.", comment: "") }
    }

    static func application(in payload: URL) throws -> URL {
        let fm = FileManager.default
        // Legacy Files-backed directories can be replaced from outside the app.
        // Refuse symbolic links at the library-version/payload boundary.
        for dir in [payload, payload.deletingLastPathComponent()] {
            let info = try dir.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
            guard info.isDirectory == true, info.isSymbolicLink == false else { throw Failure.invalidPayload }
        }
        let urls = try fm.contentsOfDirectory(at: payload, includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey])
        let apps = urls.filter { $0.pathExtension.lowercased() == "app" }
        guard !apps.isEmpty else { throw Failure.missingApp }
        guard apps.count == 1 else { throw Failure.multipleApps }
        let app = apps[0], v = try app.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
        guard v.isDirectory == true, v.isSymbolicLink != true else { throw Failure.invalidPayload }
        guard let bundle = Bundle(url: app),
              let id = bundle.bundleIdentifier, !id.isEmpty,
              let exe = bundle.infoDictionary?["CFBundleExecutable"] as? String,
              !exe.isEmpty, exe != ".", exe != "..", !exe.contains("/"), !exe.contains("\\") else { throw Failure.unreadableInfo }
        guard regularFile(app.appendingPathComponent(exe)) else { throw Failure.missingExecutable }
        return app
    }

    // Recognize common developer-provisioned packages. Deliberately conservative:
    // unsigned/ad-hoc or unprovisioned/ambiguous bundles retain the signing action.
    // Never advertise CMS metadata as a successful trust, entitlement or device check.
    static func candidate(_ app: URL) -> Bool {
        signedOutputIssue(app) == nil
    }

    // A native success alone does not prove even the required output structure.
    // This is intentionally not a trust/entitlement/installation verifier.
    static func signedOutputIssue(_ app: URL) -> ReviewedSignerFailure? {
        guard regularFile(app.appendingPathComponent("embedded.mobileprovision")) else {
            return ReviewedSignerFailure(.signerOutputProfile, status:0, member:"embedded.mobileprovision")
        }
        guard regularFile(app.appendingPathComponent("_CodeSignature/CodeResources")) else {
            return ReviewedSignerFailure(.signerOutputSeal, status:0, member:"_CodeSignature/CodeResources")
        }
        guard let exe = Bundle(url: app)?.infoDictionary?["CFBundleExecutable"] as? String,
              !exe.isEmpty, exe != ".", exe != "..", !exe.contains("/"), !exe.contains("\\") else {
            return ReviewedSignerFailure(.invalidInfo,status:0,member:"Info.plist")
        }
        let detected = app.appendingPathComponent(exe).withUnsafeFileSystemRepresentation {
            guard let path = $0 else { return false }
            return fp_embedded_signature_present(path) == 1
        }
        return detected ? nil : ReviewedSignerFailure(.signerOutputExecutable,status:0,member:exe)
    }

    static func regularFile(_ url: URL) -> Bool {
        guard let v = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]) else { return false }
        return v.isRegularFile == true && v.isSymbolicLink != true && (v.fileSize ?? 0) > 0
    }

    static func hasHint(_ uuid: String?) -> Bool {
        guard let uuid, let id = UUID(uuidString: uuid), LibraryPayload.publishedSnapshot(id) else { return false }
        // A user-visible legacy folder can contain unrelated files. Only the
        // library's private marker for this particular immutable version is a UI hint.
        return LibraryWriteMarker.isVersionOne(LibraryPayload.projection(id).appendingPathComponent(markerName))
    }
}
