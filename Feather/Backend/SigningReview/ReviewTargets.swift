import Foundation

enum ReviewTargets {
    enum Evidence { case xml([String:Any]), unsigned, signedClaimsUnavailable, invalid }
    /// Read-only, bounded inspection. Do not derive app requests from a profile's grants.
    /// Deliberately declines fat binaries and DER-only claims; never treats absence as an empty entitlement set.
    static func originalSignature(_ url: URL) -> Evidence {
        PublicSigningInputs.withStableFile(url,max:Int.max) { fd,size in
            guard size>=32 else { return Evidence.invalid }
            return inspectOriginal(FileHandle(fileDescriptor:fd,closeOnDealloc:false),size:size)
        } ?? .invalid
    }
    private static func inspectOriginal(_ f:FileHandle,size:Int) -> Evidence {
        func read(_ at: Int, _ n: Int) -> Data? {
            guard at >= 0, n >= 0, at <= size, n <= size-at, n <= 4<<20 else { return nil }
            do { try f.seek(toOffset:UInt64(at)); let d = try f.read(upToCount:n); return d?.count == n ? d : nil } catch { return nil }
        }
        func word(_ d: Data, _ i: Int, big: Bool = false) -> Int {
            let v = (0..<4).map { Int(d[i+$0]) }
            return big ? v[0]<<24 | v[1]<<16 | v[2]<<8 | v[3] : v[3]<<24 | v[2]<<16 | v[1]<<8 | v[0]
        }
        struct Slice {
            let cpu:Int, subtype:Int, nativeArm64:Bool, executableSegment:Bool
            let signature:(Int,Int)?
        }
        func u64(_ d:Data,_ i:Int,big:Bool)->UInt64 {
            let a=UInt64(word(d,i,big:big)), b=UInt64(word(d,i+4,big:big))
            return big ? ((a<<32)|b) : ((b<<32)|a)
        }
        var commandBudget=4<<20
        func inspectSlice(base:Int,length:Int)->Slice? {
            guard length>=32,let h=read(base,32) else { return nil }
            let big = [0xfeedface,0xfeedfacf].contains(word(h,0,big:true)), magic=word(h,0,big:big)
            let wide = magic==0xfeedfacf, header = wide ? 32 : 28
            let bytes=word(h,20,big:big), n=word(h,16,big:big), cpu=word(h,4,big:big)
            guard [0xfeedface,0xfeedfacf].contains(magic),word(h,12,big:big)==2,
                  n>0,n<=bytes/8,bytes<=length-header,bytes<=commandBudget,
                  let table=read(base+header,bytes) else { return nil }
            commandBudget -= bytes
            var cursor=0, signature:(Int,Int)?, executable=false
            for _ in 0..<n {
                guard cursor<=bytes-8 else { return nil }
                let cmd=word(table,cursor,big:big), span=word(table,cursor+4,big:big)
                guard span>=8,span%(wide ? 8 : 4)==0,span<=bytes-cursor else { return nil }
                if cmd==0x19 || cmd==0x01 {
                    let is64 = cmd==0x19, minimum = is64 ? 72 : 56, stride = is64 ? 80 : 68
                    guard wide==is64,span>=minimum,(span-minimum)%stride==0,
                          word(table,cursor+minimum-8,big:big)==(span-minimum)/stride else { return nil }
                    let off = is64 ? u64(table,cursor+40,big:big) : UInt64(word(table,cursor+32,big:big))
                    let size = is64 ? u64(table,cursor+48,big:big) : UInt64(word(table,cursor+36,big:big))
                    guard off<=UInt64(length),size<=UInt64(length)-off else { return nil }
                    executable = executable || ((word(table,cursor+minimum-12,big:big)&4) != 0 && size>0)
                } else if cmd==0x2c || cmd==0x21 {
                    // No interpretation of protected content.
                    guard span>=20,word(table,cursor+16,big:big)==0 else { return nil }
                } else if cmd==0x1d {
                    let off = span==16 ? word(table,cursor+8,big:big) : 0
                    let size = span==16 ? word(table,cursor+12,big:big) : 0
                    guard signature==nil,span==16,off>=header+bytes,size>=12,
                          off<=length,size<=length-off else { return nil }
                    signature=(base+off,size)
                }
                cursor += span
            }
            guard cursor==bytes,executable || signature != nil else { return nil }
            return Slice(cpu:cpu,subtype:word(h,8,big:big),nativeArm64:wide && !big && cpu==0x0100000c,executableSegment:executable,signature:signature)
        }
        guard let first = read(0,8) else { return .invalid }
        let magic = word(first,0), bigMagic = word(first,0,big:true)
        if [0xcafebabe,0xcafebabf].contains(bigMagic) || [0xcafebabe,0xcafebabf].contains(magic) {
            // The index cannot stand in for its slices. Preserve legacy Watch/mixed
            // CPU compatibility but do not infer their entitlements from one slice.
            let big = [0xcafebabe,0xcafebabf].contains(bigMagic), width = (big ? bigMagic : magic)==0xcafebabe ? 20 : 32
            let n=word(first,4,big:big), end=8+n*width
            guard n>0,n<=64,end<=size,let entries=read(8,n*width) else { return .invalid }
            var ranges=[Range<UInt64>](), architectures=Set<UInt64>(), allUnsigned=true
            for j in 0..<n {
                let i=j*width, alignment=word(entries,i+(width==20 ? 16 : 24),big:big)
                let off=width==20 ? UInt64(word(entries,i+8,big:big)) : u64(entries,i+8,big:big)
                let len=width==20 ? UInt64(word(entries,i+12,big:big)) : u64(entries,i+16,big:big)
                guard off>=UInt64(end),off<=UInt64(size),len>=32,len<=UInt64(size)-off,alignment<=31,
                      (off & ((UInt64(1)<<alignment)-1))==0,width==20 || word(entries,i+28,big:big)==0,
                      !ranges.contains(where:{$0.overlaps(off..<(off+len))}),
                      let slice=inspectSlice(base:Int(off),length:Int(len)),
                      slice.cpu==word(entries,i,big:big), slice.subtype==word(entries,i+4,big:big),
                      architectures.insert((UInt64(slice.cpu)<<32) | UInt64(slice.subtype)).inserted else { return .invalid }
                allUnsigned = allUnsigned && slice.signature==nil && slice.executableSegment
                ranges.append(off..<(off+len))
            }
            return allUnsigned ? .unsigned : .signedClaimsUnavailable
        }
        guard let slice=inspectSlice(base:0,length:size) else { return .invalid }
        // The signed/arch-specific entitlement parser below is limited to native
        // arm64. Unsupported architectures are not relabelled unsigned or malformed.
        guard let (at,len)=slice.signature else { return slice.executableSegment ? .unsigned : .invalid }
        guard slice.nativeArm64 else { return .signedClaimsUnavailable }
        guard let head=read(at,12),word(head,0,big:true)==0xfade0cc0 else { return .invalid }
        let span=word(head,4,big:true), n=word(head,8,big:true)
        guard span >= 12, span <= len, n <= (span-12)/8, n <= 1024, let index = read(at+12,n*8) else { return .invalid }
        var payload: Data?
        for j in 0..<n where word(index,8*j,big:true) == 5 {
            let off = word(index,8*j+4,big:true)
            guard payload == nil, off >= 12+n*8, off <= span-8, let blob = read(at+off,8),
                  word(blob,0,big:true) == 0xfade7171 else { return .invalid }
            let b = word(blob,4,big:true)
            guard b > 8, b <= span-off, b <= 1<<20, let d=read(at+off+8,b-8) else { return .invalid }
            payload = d
        }
        guard let payload else { return .signedClaimsUnavailable }
        guard let claims = (try? PropertyListSerialization.propertyList(from:payload,format:nil)) as? [String:Any] else { return .invalid }; return .xml(claims)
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
            var evidence: Evidence = .invalid
            if let name, name != ".", name != "..", !name.isEmpty, !name.contains("/"), !name.contains("\\"), !name.utf8.contains(0) {
                evidence = originalSignature(dir.appendingPathComponent(name))
            }
            report.targets.append(inputs.target(i,id:dict?["CFBundleIdentifier"] as? String,evidence:evidence))
        }
        if incomplete { report.targets.append(.init(id:dirs.count,bundleID:nil,main:false,checks:[.init("Target inventory",.blocked,"Some targets could not be enumerated. Check the bundle in Xcode.")])) }
        return report
    }
}
