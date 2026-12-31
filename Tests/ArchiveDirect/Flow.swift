import Foundation

private final class Box: @unchecked Sendable {
	private let mutex=NSLock()
	private var value:DirectArchiveCapture?
	func put(_ v:DirectArchiveCapture){mutex.lock(); value=v; mutex.unlock()}
	func get()->DirectArchiveCapture? {mutex.lock();defer{mutex.unlock()};return value}
}
@main struct DirectCheck {
	static func main() async throws {
		let root=URL(fileURLWithPath:CommandLine.arguments[1],isDirectory:true)
		let hub=ArchiveImportIndex(root:root.appendingPathComponent("original-identities"))
		let source=root.appendingPathComponent("standard.ipa"), store=root.appendingPathComponent("swift-cas")
		let id=UUID(), box=Box()
		let first=try await hub.resolve(source:source,hashProgress:{_,_ in},isCancelled:{false},validate:{_ in false},extract:{ pin in
			guard let captured=try await pin.captureDirect(store:store,version:id,encoding:0,progress:{_,_ in},isCancelled:{false})
			else{fatalError("standard member set unexpectedly fell back")}
			box.put(captured)
		})
		guard case .extracted(let lease)=first,let captured=box.get() else{fatalError("missing capture ownership")}
		precondition(captured.appName=="Test.app" && captured.manifestSHA256.count==64)
		precondition(captured.inflatedBytes>0 && captured.resumedBytes==0 && captured.resumedMembers==0)
		try lease.publish(versionID:id,manifestSHA256:captured.manifestSHA256)
		let second=try await hub.resolve(source:source,hashProgress:{_,_ in},isCancelled:{false},validate:{ record in
			var stats=FSSnapshotStats()
			let rc=fs_snapshot(Int32(FS_VALIDATE),store.path,record.versionID.uuidString.lowercased(),nil,nil,nil,nil,&stats)
			let sha=withUnsafeBytes(of:&stats.manifest_sha256){String(decoding:$0.prefix(while:{$0 != 0}),as:UTF8.self)}
			return rc==0 && sha==record.manifestSHA256
		},extract:{_ in fatalError("identical import was decoded again")})
		guard case .reused(let receipt)=second, receipt.versionID==id else{fatalError("verified receipt not reused")}

        let named=root.appendingPathComponent("unicode-direct.ipa"), namedID=UUID()
        let namedResult=try await hub.resolve(source:named,hashProgress:{_,_ in},isCancelled:{false},validate:{_ in false},extract:{pin in
            guard let cap=try await pin.captureDirect(store:store,version:namedID,encoding:0,progress:{_,_ in},isCancelled:{false}),
                  cap.appName=="Test.app",cap.manifestSHA256.count==64 else {fatalError("supported UTF-8 tree failed direct CAS")}
        })
        guard case .extracted(let namedLease)=namedResult else {fatalError("missing captured UTF-8 candidate")}
        namedLease.close()

        // A genuine, still-supported staged fallback: a well-formed archive
        // containing optional member metadata our direct sink cannot preserve.
        // Plain UTF-8 names no longer require or permit a fallback assertion.
        let legacy=root.appendingPathComponent("foreign-extra-fallback.ipa"), fallbackID=UUID()
		let compatibility=root.appendingPathComponent("compatibility",isDirectory:true)
		try FileManager.default.createDirectory(at:compatibility,withIntermediateDirectories:false)
		let decision=try await hub.resolve(source:legacy,hashProgress:{_,_ in},isCancelled:{false},validate:{_ in false},extract:{pin in
			let d=try await pin.captureDirect(store:store,version:fallbackID,encoding:0,progress:{_,_ in},isCancelled:{false})
			precondition(d==nil)
			var stats=FSSnapshotStats()
			precondition(fs_snapshot(Int32(FS_EXISTS),store.path,fallbackID.uuidString.lowercased(),nil,nil,nil,nil,&stats) != 0)
			try await pin.extract(to:compatibility,progress:{_,_ in},isCancelled:{false})
		})
		guard case .extracted(let l)=decision else{fatalError("unexpected compatibility result")};l.close()
        let restored=try Data(contentsOf:compatibility.appendingPathComponent("Payload/Test.app/extra"))
        precondition(restored==Data([0x78]))
        let badTime = root.appendingPathComponent("conflicting-time.ipa")
        let expectedAt = try String(contentsOf:root.appendingPathComponent("conflicting-time.offset"),encoding:.utf8)
        do {
            _ = try await hub.resolve(source:badTime,hashProgress:{_,_ in},isCancelled:{false},validate:{_ in false},extract:{ pin in
                _ = try await pin.captureDirect(store:store,version:UUID(),encoding:0,progress:{_,_ in},isCancelled:{false})
            })
            fatalError("unsupported conflicting local/central timestamp was not rejected")
        } catch {
            let e=error as NSError
            precondition(e.domain=="Feather.ArchiveIO" && e.code==Int(FAR_INVALID_ARCHIVE.rawValue))
            precondition(e.userInfo["FeatherArchivePart"] as? String == "extraField")
            precondition(e.userInfo["FeatherArchiveMember"] as? String == "Payload/Test.app/files/data")
            precondition((e.userInfo["FeatherArchiveOffset"] as? NSNumber)?.int64Value == Int64(expectedAt))
        }
        print("PASS: actual pinned Swift error carries validated relative member, native stage and absolute byte offset")
		print("PASS: Swift coordinated pinned source -> direct CAS, durable receipt reused with no second decode, compatibility fallback on the same fd without publishing")
	}
}
