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
