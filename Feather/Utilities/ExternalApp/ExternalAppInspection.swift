// No Bundle(url:), file enumeration by URL, executable loading or writes to the source.
import Foundation
import CryptoKit
import Darwin

enum ExternalAppError: Error, LocalizedError, Equatable {
    case select, changed, unsupported, filename
    case bundleMetadata, executable, protectedContent, directSigningMaterials

    var errorDescription: String? {
        switch self {
        case .filename: return ExternalAppWords.t("This app contains an unsupported filename or two names that differ only in case. This version accepts portable ASCII names.")
        case .select: return ExternalAppWords.t("The selected folder must be an .app or contain exactly one .app.")
        case .changed: return ExternalAppWords.t("The folder changed or access expired. Choose it again.")
        case .unsupported: return ExternalAppWords.t("Unsupported app folder")
        case .bundleMetadata: return ExternalAppWords.t("Unsupported bundle structure or metadata. Choose a complete build with a readable Info.plist and bundle identifier.")
        case .executable: return ExternalAppWords.t("An executable or library is missing or unsupported. Choose a complete arm64 iOS device build.")
        case .protectedContent: return ExternalAppWords.t("Feather found signs of protected or store-distributed content. Ask the developer for a development build.")
        case .directSigningMaterials: return ExternalAppWords.t("Direct installation needs a signed build with its provisioning profile. Choose a signed build or sign your own app.")
        }
    }
}

enum ExternalAppWords {
    static func t(_ key: String) -> String { NSLocalizedString(key, tableName: "ExternalApp", comment: "") }
}

struct ExternalAppInspection: Sendable {
    let name: String
    let identifier: String
    let version: String
    let bundleVersion: String
    let executable: String
    let logicalBytes: Int64
    let signatureCandidate: Bool
    // A bounded inventory identity, NOT a digest of resource contents or an Apple trust result.
    let generation: Data

    static func inspect(_ tree: OpaquePointer, requireCandidate: Bool = false, cancelled: () -> Bool) throws -> Self {
        let count = fe_app_tree_count(tree)
        guard count > 0, let rawName = fe_app_tree_name(tree) else { throw ExternalAppError.select }
        let name = String(cString: rawName)
        var targets = [("", "app")], libraries = [UInt64](), hash = SHA256()
        var rootID = "", rootExe = "", version = "", build = "", candidate = false
        for i in 0..<count {
            if cancelled() { throw CancellationError() }
            guard let p = fe_app_tree_path(tree, i) else { throw ExternalAppError.changed }
            let path = String(cString: p)
            var stat = FEAppTreeIdentity()
            guard fe_app_tree_identity(tree,i,&stat) == 0 else { throw ExternalAppError.changed }
            // Explicit length framing. Paths use admitted raw UTF-8; metadata, not atime or absolute paths.
            let fields = [UInt64(strlen(p)),stat.device,stat.inode,stat.size,stat.mode,stat.uid,stat.gid,
                          stat.nlink,stat.mtime_sec,stat.mtime_nsec,stat.ctime_sec,stat.ctime_nsec].map { $0.bigEndian }
            fields.withUnsafeBytes { hash.update(bufferPointer: $0) }
            hash.update(bufferPointer: UnsafeRawBufferPointer(start: p, count: strlen(p)))
            guard i != 0 else { continue }
            let leaf = path.split(separator: "/").last.map(String.init) ?? ""
            let suffix = (leaf as NSString).pathExtension
            let ext = suffix.lowercased()
            if leaf.caseInsensitiveCompare("SC_Info") == .orderedSame || leaf == "_MASReceipt" {
                throw ExternalAppError.protectedContent
            }
            let isDir = stat.mode & UInt64(S_IFMT) == UInt64(S_IFDIR)
            if isDir && ["app","appex","framework","bundle","xpc","plugin"].contains(ext) {
                guard suffix == ext, targets.count < 128 else { throw ExternalAppError.bundleMetadata }
                targets.append((path,ext))
            }
            if !isDir && ext == "dylib" {
                guard libraries.count < 2048 else { throw ExternalAppError.bundleMetadata }; libraries.append(i)
            }
        }

        func index(_ path: String) -> UInt64? {
            var i: UInt64 = 0
            guard fe_app_tree_find(tree,path,&i) == 0 else { return nil }
            return i
        }
        func descriptor<T>(_ i: UInt64, _ body: (Int32, UInt64) throws -> T) throws -> T {
            var fd: Int32 = -1
            guard fe_app_tree_open_file(tree,i,&fd) == 0 else { throw ExternalAppError.changed }; defer { close(fd) }
            let result = Result { try body(fd, fe_app_tree_size(tree,i)) }
            guard fe_app_tree_check_file(tree,i,fd) == 0 else { throw ExternalAppError.changed }
            return try result.get()
        }

        func checkProgram(_ fd: Int32, _ size: UInt64, _ kind: UInt32) throws {
            switch fe_external_program_status(fd,size,kind) {
            case FE_EXTERNAL_PROGRAM_SUPPORTED: return
            case FE_EXTERNAL_PROGRAM_PROTECTED: throw ExternalAppError.protectedContent
            case FE_EXTERNAL_PROGRAM_READ_ERROR: throw ExternalAppError.changed
            default: throw ExternalAppError.executable
            }
        }

        func hasRegular(_ path: String) -> Bool {
            guard let i = index(path) else { return false }
            return fe_app_tree_mode(tree,i) & UInt32(S_IFMT) == UInt32(S_IFREG) && fe_app_tree_size(tree,i)>0
        }

        for (prefix,ext) in targets {
            if cancelled() { throw CancellationError() }
            let base = prefix.isEmpty ? "" : prefix + "/"
            let resource = ext == "bundle" || ext == "plugin"
            guard let info = index(base + "Info.plist") else {
                if resource { continue }; throw ExternalAppError.bundleMetadata
            }
            guard fe_app_tree_mode(tree,info) & UInt32(S_IFMT) == UInt32(S_IFREG) else { throw ExternalAppError.bundleMetadata }
            let dict: [String:Any] = try descriptor(info) { fd, size in
                guard (1...UInt64(4<<20)).contains(size) else { throw ExternalAppError.bundleMetadata }
                guard let data = try? FileHandle(fileDescriptor:fd,closeOnDealloc:false).read(upToCount:Int(size)+1),
                      data.count == Int(size) else { throw ExternalAppError.changed }
                guard let d = try? PropertyListSerialization.propertyList(from:data,format:nil) as? [String:Any]
                else { throw ExternalAppError.bundleMetadata }
                return d
            }
            if resource && dict["CFBundleExecutable"] == nil { continue }
            guard let id = dict["CFBundleIdentifier"] as? String, !id.isEmpty, id.utf8.count <= 255,
                  !id.split(separator:".",omittingEmptySubsequences:false).contains(where: { $0.isEmpty }),
                  id.utf8.allSatisfy({ (65...90).contains($0) || (97...122).contains($0) || (48...57).contains($0) || $0==45 || $0==46 }) else { throw ExternalAppError.bundleMetadata }
            guard let exe = dict["CFBundleExecutable"] as? String, !exe.isEmpty, exe.utf8.count<=255,
                  exe != ".", exe != "..", exe.unicodeScalars.allSatisfy({ !CharacterSet.controlCharacters.contains($0) }),
                  !exe.contains("/"), !exe.contains("\\"), !exe.contains(":"),
                  let program = index(base + exe), fe_app_tree_mode(tree,program) & UInt32(S_IFMT) == UInt32(S_IFREG),
                  fe_app_tree_mode(tree,program) & 0o111 != 0 else { throw ExternalAppError.executable }
            let packageType = dict["CFBundlePackageType"] as? String
            if let type = ["app":"APPL","appex":"XPC!","xpc":"XPC!","framework":"FMWK"][ext],
               packageType != nil && packageType != type { throw ExternalAppError.bundleMetadata }
            let kind: UInt32 = ext == "framework" ? 6 : (resource ? 8 : 2)
            let isRoot = prefix.isEmpty
            let present = try descriptor(program) { fd, n in
                try checkProgram(fd,n,kind)
                return (isRoot || requireCandidate) && fe_external_signature_hint(fd,n) == 1
            }
            if requireCandidate {
                guard present,hasRegular(base + "_CodeSignature/CodeResources") else {throw ExternalAppError.directSigningMaterials}
                if ext=="app" || ext=="appex" {
                    guard hasRegular(base + "embedded.mobileprovision") else {throw ExternalAppError.directSigningMaterials}
                }
            }
            if isRoot {
                rootID = id; rootExe = exe
                func field(_ key: String) -> String? {
                    guard let value = dict[key] as? String, !value.isEmpty, value.utf8.count <= 128,
                          value.unicodeScalars.allSatisfy({ !CharacterSet.controlCharacters.contains($0) }) else { return nil }
                    return value
                }
                build = field("CFBundleVersion") ?? ""
                version = field("CFBundleShortVersionString") ?? build
                candidate = present && hasRegular("embedded.mobileprovision") && hasRegular("_CodeSignature/CodeResources")
            }
        }
        for i in libraries {
            if cancelled() { throw CancellationError() }
            try descriptor(i) { fd,n in try checkProgram(fd,n,6) }
        }
        guard !rootID.isEmpty else { throw ExternalAppError.bundleMetadata }
        return Self(name:name,identifier:rootID,version:version,bundleVersion:build,executable:rootExe,logicalBytes:Int64(clamping:fe_app_tree_bytes(tree)),
                    signatureCandidate:candidate,generation:Data(hash.finalize()))
    }
}
