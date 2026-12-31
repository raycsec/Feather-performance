import Foundation
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

/// Local synthetic files/read-only handles; no certificates, keys or user packages.
func freshFileFixtures(_ parent:URL)throws {
    // After the real Foundation replacement steps, publish a separate synthetic
    // generation with each possible mode. Never change the pinned original inode.
    for mode:mode_t in [0o444,0o600] { try freshFileFixture(parent,finalMode:mode) }
}
private func freshFileFixture(_ parent:URL,finalMode:mode_t)throws {
    let fm=FileManager.default,folder=parent.appendingPathComponent("fresh-file-fixtures-\(finalMode)",isDirectory:true)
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
    // The staging inode is new in this private fixture directory. Give it its
    // intended mode before rename, never chmod the name shared with the reader.
    let replacement=folder.appendingPathComponent("replacement")
    try a.write(to:replacement,options:.withoutOverwriting)
    precondition(chmod(replacement.path,finalMode)==0)
    var replaced=false
    let raced:Data?=PublicSigningInputs.withStableFile(url,max:200) { fd,n in
        precondition(rename(replacement.path,url.path)==0);replaced=true
        let bytes=PublicSigningInputs.readExact(fd,length:n);precondition(bytes==a);return bytes
    }
    precondition(replaced && raced==nil)
    var held=stat(),now=stat()
    precondition(fstat(old.fileDescriptor,&held)==0 && lstat(url.path,&now)==0)
    precondition(held.st_mode & 0o777 == 0o444 && now.st_mode & 0o777 == finalMode)
    precondition(held.st_dev==now.st_dev && held.st_ino != now.st_ino)
    try old.seek(toOffset:0);let stillOriginal=try old.readToEnd();precondition(stillOriginal==a)
    reviewTrace("independent:truncate; previous replacement mode="+String(finalMode,radix:8))
    // O_EXCL proves this is a new test-only inode, not either generation above.
    let shortURL=folder.appendingPathComponent("writable-short")
    let writer=open(shortURL.path,O_RDWR|O_CREAT|O_EXCL|O_CLOEXEC|O_NOFOLLOW,0o600)
    guard writer>=0 else { preconditionFailure("create short fixture errno=\(errno)") }
    defer { _=close(writer) }
    var writable=stat()
    precondition(fstat(writer,&writable)==0 && writable.st_mode & 0o777 == 0o600)
    precondition(a.withUnsafeBytes { pwrite(writer,$0.baseAddress!,a.count,0) } == a.count)
    var truncated=false
    let short:Data?=PublicSigningInputs.withStableFile(shortURL,max:200) { fd,n in
        var reader=stat();precondition(fstat(fd,&reader)==0 && reader.st_ino==writable.st_ino && reader.st_dev==writable.st_dev && n==a.count)
        guard ftruncate(writer,5)==0 else { preconditionFailure("truncate private writable fixture errno=\(errno)") }
        truncated=true
        let bytes=PublicSigningInputs.readExact(fd,length:n);precondition(bytes==nil);return bytes
    }
    precondition(truncated && short==nil)
    reviewTrace("independent:empty-link-fifo")
    let empty=folder.appendingPathComponent("empty"),target=folder.appendingPathComponent("link-target")
    let link=folder.appendingPathComponent("link"),pipe=folder.appendingPathComponent("pipe")
    try Data().write(to:empty,options:.withoutOverwriting);precondition(PublicSigningInputs.boundedFile(empty,max:10)==nil)
    try a.write(to:target,options:.withoutOverwriting);precondition(PublicSigningInputs.boundedFile(target,max:200)==a)
    try fm.createSymbolicLink(at:link,withDestinationURL:target)
    precondition(PublicSigningInputs.boundedFile(link,max:200)==nil && mkfifo(pipe.path,0o600)==0)
    precondition(PublicSigningInputs.boundedFile(pipe,max:200)==nil)
    reviewTrace("PASS same-URL generations, old readonly inode, short read, replaced inode, bounds, link and FIFO")
}
