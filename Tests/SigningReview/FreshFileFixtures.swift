import Foundation
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

/// Local synthetic files/read-only handles; no certificates, keys or user packages.
func freshFileFixtures(_ parent:URL)throws {
    let fm=FileManager.default,folder=parent.appendingPathComponent("fresh-file-fixtures",isDirectory:true)
    try fm.createDirectory(at:folder,withIntermediateDirectories:false)
    let name=folder.appendingPathComponent("generation.plist")
    let a=Data(repeating:45,count:101),b=Data(repeating:72,count:151),c=Data(repeating:73,count:151)
    try a.write(to:name)
    // Cache resource values on exactly the URL retained over subsequent replacements.
    let keys:[URLResourceKey]=[.fileSizeKey,.isRegularFileKey,.isSymbolicLinkKey]
    let entries=try fm.contentsOfDirectory(at:folder,includingPropertiesForKeys:keys)
    let url=entries.first { $0.lastPathComponent=="generation.plist" }!
    let cached=try url.resourceValues(forKeys:Set(keys));precondition(cached.fileSize==a.count)
    guard chmod(url.path,0o444)==0 else { throw CocoaError(.fileWriteNoPermission) }
    let old=try FileHandle(forReadingFrom:url);defer{try? old.close()}
    reviewTrace("same-url:readonly-original")
    precondition(PublicSigningInputs.boundedFile(url,max:200)==a)
    try b.write(to:url,options:.atomic)
    let observed=try url.resourceValues(forKeys:Set(keys)).fileSize
    reviewTrace("same-url:longer-replacement; Foundation size "+(observed==b.count ? "fresh" : "not-current"))
    precondition(PublicSigningInputs.boundedFile(url,max:200)==b)
    let original=try old.readToEnd();precondition(original==a) // old inode was not altered.
    reviewTrace("same-url:equal-length-and-shorter")
    try c.write(to:url,options:.atomic);precondition(PublicSigningInputs.boundedFile(url,max:200)==c)
    try a.write(to:url,options:.atomic);precondition(PublicSigningInputs.boundedFile(url,max:101)==a)
    precondition(PublicSigningInputs.boundedFile(url,max:100)==nil && PublicSigningInputs.boundedFile(folder,max:200)==nil)
    reviewTrace("same-url:mid-read-name-replacement")
    let raced:Data?=PublicSigningInputs.withStableFile(url,max:200) { fd,n in
        // Return all old bytes, but a different inode now owns the reviewed name.
        guard (try? a.write(to:url,options:.atomic)) != nil else { preconditionFailure("private fixture replacement") }
        let bytes=PublicSigningInputs.readExact(fd,length:n);precondition(bytes==a);return bytes
    }
    precondition(raced==nil)
    reviewTrace("same-url:truncate-and-empty")
    let short:Data?=PublicSigningInputs.withStableFile(url,max:200) { fd,n in
        precondition(truncate(url.path,5)==0)
        let bytes=PublicSigningInputs.readExact(fd,length:n);precondition(bytes==nil);return bytes
    }
    precondition(short==nil);try Data().write(to:url);precondition(PublicSigningInputs.boundedFile(url,max:10)==nil)
    let link=folder.appendingPathComponent("link"),pipe=folder.appendingPathComponent("pipe")
    try a.write(to:url);try fm.createSymbolicLink(at:link,withDestinationURL:url)
    precondition(PublicSigningInputs.boundedFile(link,max:200)==nil && mkfifo(pipe.path,0o600)==0)
    precondition(PublicSigningInputs.boundedFile(pipe,max:200)==nil)
    reviewTrace("PASS same-URL generations, old readonly inode, short read, replaced inode, bounds, link and FIFO")
}
