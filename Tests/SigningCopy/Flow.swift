// Exercise the production pinned import decision, persisted receipt, normal
// verified materialization and signing admission. No signer/identity or install.
import Foundation

private actor ResultBox {
    var seal: String?
    func put(_ value: String) { seal = value }
}

@main enum SigningCopyWitness {
    static func main() async throws {
        let args = CommandLine.arguments
        let source = URL(fileURLWithPath: args[1]), root = URL(fileURLWithPath: args[2], isDirectory:true)
        let appName = args[3], expectedVersion = args[4], fallback = args[5] == "stage"
        let fm = FileManager.default, id = UUID()
        let snapshots = BundleSnapshots(root:root.appendingPathComponent("store"))
        let index = ArchiveImportIndex(root:root.appendingPathComponent("index"))
        let box = ResultBox()
        let first = try await index.resolve(source:source,hashProgress:{_,_ in},isCancelled:{false},validate:{_ in false},extract:{ pin in
            if let stats = try await pin.captureDirect(store:snapshots.root,version:id,encoding:1,progress:{_,_ in},isCancelled:{false}) {
                precondition(!fallback)
                await box.put(stats.manifestSHA256)
            } else {
                precondition(fallback)
                let stage=root.appendingPathComponent("stage")
                try fm.createDirectory(at:stage,withIntermediateDirectories:false)
                try await pin.extract(to:stage,progress:{_,_ in},isCancelled:{false})
                let stats=try await snapshots.capture(app:stage.appendingPathComponent("Payload").appendingPathComponent(appName),version:id)
                await box.put(stats.manifestSHA256)
            }
        })
        guard case .extracted(let reservation)=first,let seal=await box.seal else { fatalError("no committed import") }
        try reservation.publish(versionID:id,manifestSHA256:seal)
        let again=try await index.resolve(source:source,hashProgress:{_,_ in},isCancelled:{false},validate:{ receipt in
            try await snapshots.validate(version:receipt.versionID) == receipt.manifestSHA256
        },extract:{ _ in fatalError("failed to reuse verified import") })
        guard case .reused(let receipt)=again,receipt.versionID==id,receipt.manifestSHA256==seal else { fatalError("wrong generation") }
        func fresh(_ name:String) throws -> URL {
            let dir=root.appendingPathComponent(name,isDirectory:true)
            try fm.createDirectory(at:dir,withIntermediateDirectories:false)
            return dir
        }
        let verified=try await snapshots.materialize(version:receipt.versionID,into:fresh("valid"),expectedManifest:receipt.manifestSHA256)
        try await LegacySigningAdmission.check(verified,cancelled:{false})
        let metadata=try LibraryAppMetadata.read(verified)
        precondition(metadata.version==expectedVersion && verified.lastPathComponent==appName)

        // A manual library selection has no prior import-route checkpoint.
        let manual=try await snapshots.materialize(version:id,into:fresh("manual"))
        try await LegacySigningAdmission.check(manual,cancelled:{false})

        let stale=try fresh("stale")
        let otherSeal=String(seal.dropLast())+(seal.last=="0" ? "1" : "0")
        do {
            _ = try await snapshots.materialize(version:id,into:stale,expectedManifest:otherSeal)
            fatalError("accepted a stale route checkpoint")
        } catch is SnapshotGenerationChanged { }
        let staleFiles=try fm.contentsOfDirectory(atPath:stale.path);precondition(staleFiles.isEmpty)

        // Mutate only an isolated test store's referenced object (not the IPA).
        // Preserve inode and mode so only checking the actual bytes will catch it.
        let refs=snapshots.root.appendingPathComponent(id.uuidString.lowercased()).appendingPathComponent("refs")
        if geteuid() != 0 {
            // A read-only directory can be opened but looking up a child also requires
            // search permission. The original bytes, digest and ref relationship are intact.
            let denied=try fresh("denied")
            try fm.setAttributes([.posixPermissions:0o400],ofItemAtPath:refs.path)
            do {
                _=try await snapshots.materialize(version:id,into:denied)
                fatalError("unreadable references were accepted")
            } catch let error as NSError {
                precondition(error.domain==NSPOSIXErrorDomain && error.code==Int(EACCES))
            }
            try fm.setAttributes([.posixPermissions:0o700],ofItemAtPath:refs.path)
            let files=try fm.contentsOfDirectory(atPath:denied.path);precondition(files.isEmpty)
        }
        let object=try fm.contentsOfDirectory(at:refs,includingPropertiesForKeys:nil).first!
        func refuse(_ label:String, expected:String?, check:Int32) async throws {
            let out=try fresh(label)
            do {
                _ = try await snapshots.materialize(version:id,into:out,expectedManifest:expected)
                fatalError("accepted damaged store")
            } catch let error as SnapshotRestoreIntegrity { precondition(error.errorCode==Int(check)) }
            let contents=try fm.contentsOfDirectory(atPath:out.path);precondition(contents.isEmpty)
        }
        // Only the original inode relationship authorizes this reference, not an
        // unrelated physical file carrying identical bytes or the same name.
        let held=refs.deletingLastPathComponent().appendingPathComponent("temporary-fixture-link")
        try fm.moveItem(at:object,to:held);try fm.copyItem(at:held,to:object)
        try await refuse("wrong-reference",expected:nil,check:Int32(FS_CHECK_REFERENCE))
        try fm.removeItem(at:object);try fm.moveItem(at:held,to:object)

        func flip(_ file:URL) throws {
            try fm.setAttributes([.posixPermissions:0o600],ofItemAtPath:file.path)
            let handle=try FileHandle(forUpdating:file)
            var byte=try handle.read(upToCount:1)!;byte[0] ^= 1
            try handle.seek(toOffset:0);try handle.write(contentsOf:byte);try handle.close()
            try fm.setAttributes([.posixPermissions:0o400],ofItemAtPath:file.path)
        }
        let savedSeal=refs.deletingLastPathComponent().appendingPathComponent("seal")
        try flip(savedSeal)
        try await refuse("wrong-manifest",expected:otherSeal,check:Int32(FS_CHECK_MANIFEST))
        try flip(savedSeal)
        try flip(object)
        // A bad route checkpoint must not mask actual object corruption.
        try await refuse("wrong-object",expected:otherSeal,check:Int32(FS_CHECK_OBJECT))
        try await refuse("wrong-manual-object",expected:nil,check:Int32(FS_CHECK_OBJECT))

        let malformed=try fresh("Invalid.app")
        try Data([0,0,0xff,0]).write(to:malformed.appendingPathComponent("Info.plist"))
        do {
            try await LegacySigningAdmission.check(malformed,cancelled:{false});fatalError("accepted invalid plist")
        } catch is LegacySigningAdmission.InvalidBundleInfo { }
        print("PASS: \(expectedVersion), verified receipt and signing copy; stale checkpoint, bad reference, seal, object and invalid metadata refused separately")
    }
}
