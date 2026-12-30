import Foundation

enum ReviewTargets {
    /// Read-only, bounded inspection. Do not derive app requests from a profile's grants.
    /// Deliberately declines fat binaries and DER-only claims; never treats absence as an empty entitlement set.
    static func xmlClaims(_ url: URL) -> [String:Any]? {
        guard let v = try? url.resourceValues(forKeys:[.isRegularFileKey,.isSymbolicLinkKey,.fileSizeKey]), v.isRegularFile == true,
              v.isSymbolicLink == false, let size = v.fileSize, size >= 32, let f = try? FileHandle(forReadingFrom:url) else { return nil }
        defer { try? f.close() }
        func read(_ at: Int, _ n: Int) -> Data? {
            guard at >= 0, n >= 0, at <= size, n <= size-at, n <= 4<<20 else { return nil }
            do { try f.seek(toOffset:UInt64(at)); let d = try f.read(upToCount:n); return d?.count == n ? d : nil } catch { return nil }
        }
        func word(_ d: Data, _ i: Int, big: Bool = false) -> Int {
            let v = (0..<4).map { Int(d[i+$0]) }
            return big ? v[0]<<24 | v[1]<<16 | v[2]<<8 | v[3] : v[3]<<24 | v[2]<<16 | v[1]<<8 | v[0]
        }
        guard let header = read(0,32), word(header,0) == 0xfeedfacf, let table = read(32,word(header,20)),
              word(header,16) <= table.count / 8 else { return nil }
        var offset = 0, signature: (Int,Int)?
        for _ in 0..<word(header,16) {
            guard offset+8 <= table.count else { return nil }
            let cmd = word(table,offset), len = word(table,offset+4)
            guard len >= 8, len <= table.count-offset else { return nil }
            if cmd == 0x1d {
                guard signature == nil, len == 16 else { return nil }
                signature = (word(table,offset+8),word(table,offset+12))
            }
            offset += len
        }
        guard offset == table.count, let (at,len) = signature, len >= 12, at <= size, len <= size-at,
              let head = read(at,12), word(head,0,big:true) == 0xfade0cc0 else { return nil }
        let span=word(head,4,big:true), n=word(head,8,big:true)
        guard span >= 12, span <= len, n <= (span-12)/8, n <= 1024, let index = read(at+12,n*8) else { return nil }
        var payload: Data?
        for j in 0..<n where word(index,8*j,big:true) == 5 {
            let off = word(index,8*j+4,big:true)
            guard payload == nil, off >= 12+n*8, off <= span-8, let blob = read(at+off,8),
                  word(blob,0,big:true) == 0xfade7171 else { return nil }
            let b = word(blob,4,big:true)
            guard b > 8, b <= span-off, b <= 1<<20, let d=read(at+off+8,b-8) else { return nil }
            payload = d
        }
        guard let payload else { return nil }
        return (try? PropertyListSerialization.propertyList(from:payload,format:nil)) as? [String:Any]
    }

    static func review(app: URL, inputs: ReviewInputs, cancelled: () -> Bool) throws -> SignatureReview {
        var report = inputs.summary(), dirs = [app], incomplete = false
        let keys: [URLResourceKey] = [.isDirectoryKey,.isSymbolicLinkKey]
        let enumerator = FileManager.default.enumerator(at:app,includingPropertiesForKeys:keys, options:[],
                                                       errorHandler:{ _,_ in incomplete=true; return false })
        var seen = 0
        if let enumerator {
            for case let u as URL in enumerator {
                if cancelled() { throw CancellationError() }; seen += 1
                guard seen <= 500_000, dirs.count < 128 else { incomplete=true; break }
                guard let v = try? u.resourceValues(forKeys:Set(keys)) else { incomplete=true; break }
                if v.isSymbolicLink == true { enumerator.skipDescendants(); if ["app","appex"].contains(u.pathExtension) { incomplete=true }; continue }
                if v.isDirectory == true && ["app","appex"].contains(u.pathExtension) { dirs.append(u) }
            }
        } else { incomplete=true }
        for (i,dir) in dirs.enumerated() {
            if cancelled() { throw CancellationError() }
            let data = PublicSigningInputs.boundedFile(dir.appendingPathComponent("Info.plist"),max:4<<20)
            let dict = data.flatMap { (try? PropertyListSerialization.propertyList(from:$0,format:nil)) as? [String:Any] }
            let name = dict?["CFBundleExecutable"] as? String
            var claims: [String:Any]?
            if let name, name != ".", name != "..", !name.isEmpty, !name.contains("/"), !name.contains("\\"), !name.utf8.contains(0) {
                claims = xmlClaims(dir.appendingPathComponent(name))
            }
            report.targets.append(inputs.target(i,id:dict?["CFBundleIdentifier"] as? String,requested:claims))
        }
        if incomplete { report.targets.append(.init(id:dirs.count,bundleID:nil,main:false,checks:[.init("Target inventory",.unknown,"Some targets could not be enumerated. Check the bundle in Xcode.")])) }
        return report
    }
}
