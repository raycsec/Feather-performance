import Foundation
let fm = FileManager.default
let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
try fm.createDirectory(at: root, withIntermediateDirectories: false)
defer { try? fm.removeItem(at: root) }
let marker = root.appendingPathComponent("pending/version")
let lock = NSLock()
final class Count: @unchecked Sendable { var winners = 0 }
let n = Count()
DispatchQueue.concurrentPerform(iterations: 32) { _ in
    do { try LibraryWriteMarker.reserve(marker); lock.lock(); n.winners += 1; lock.unlock() } catch { }
}
precondition(n.winners == 1)
let data = try Data(contentsOf: marker)
precondition(data == Data([1]))
let missing = root.appendingPathComponent("another")
let dangling = root.appendingPathComponent("dangling")
try fm.createSymbolicLink(at: dangling, withDestinationURL: missing)
let exists = try LibraryWriteMarker.exists(dangling), absent = try !LibraryWriteMarker.exists(missing)
precondition(exists && absent)
let invalid = marker.appendingPathComponent("child")
do { _ = try LibraryWriteMarker.exists(invalid); fatalError("ENOTDIR cannot be treated as an absent version") }
catch let e as NSError { precondition(e.domain == NSPOSIXErrorDomain && e.code == Int(ENOTDIR)) }
print("PASS: one capture reservation among 32 writers; dangling entries and definite I/O failures are not absence")
let app = root.appendingPathComponent("NoLoader.app")
try fm.createDirectory(at: app, withIntermediateDirectories: false)
let info = app.appendingPathComponent("Info.plist")
func write(_ icon: String) throws {
    let plist: [String: Any] = ["CFBundleIdentifier": "org.example.synthetic", "CFBundleDisplayName": "展示样本", "CFBundleShortVersionString": "2.7", "CFBundleExecutable": "NotPresent", "CFBundleIcons": ["CFBundlePrimaryIcon": ["CFBundleIconFiles": [icon]]]]
    try PropertyListSerialization.data(fromPropertyList: plist, format: .binary, options: 0).write(to: info)
}
try write("Icon60")
let meta = try LibraryAppMetadata.read(app)
precondition(meta.identifier == "org.example.synthetic" && meta.displayName == "展示样本" && meta.icon == "Icon60" && meta.version == "2.7")
try write("../unrelated")
let unsafeIcon = try LibraryAppMetadata.read(app).icon
precondition(unsafeIcon == nil)
try fm.removeItem(at: info); try fm.createSymbolicLink(at: info, withDestinationURL: marker)
do { _ = try LibraryAppMetadata.read(app); fatalError("Followed an Info.plist symlink") } catch {}
try fm.removeItem(at: info)
precondition(fm.createFile(atPath: info.path, contents: Data()))
let large = try FileHandle(forWritingTo: info)
try large.truncate(atOffset: 4*1024*1024+1); try large.close()
do { _ = try LibraryAppMetadata.read(app); fatalError("Unbounded plist accepted") } catch {}
print("PASS: bounded projection metadata with no executable, validated icon paths and no symlink traversal")
precondition(LibraryWriteMarker.isVersionOne(marker))
precondition(!LibraryWriteMarker.isVersionOne(dangling))
let fake = root.appendingPathComponent("fake"); try Data([0]).write(to: fake)
precondition(!LibraryWriteMarker.isVersionOne(fake))
try Data([1,1]).write(to: fake)
precondition(!LibraryWriteMarker.isVersionOne(fake))
let alias = root.appendingPathComponent("alias"); try fm.linkItem(at: marker, to: alias)
precondition(!LibraryWriteMarker.isVersionOne(alias))
print("PASS: structurally valid private marker only; reject links, wrong size and wrong schema")
