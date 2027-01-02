// Linux-only deterministic lifetime/feedback model, compiling the exact production coordinator.
// Not iOS sandbox/provider evidence: the independent Apple UI gate is required.
import Foundation
@propertyWrapper struct Published<T> { var wrappedValue: T }
protocol ObservableObject {}
final class Grants: @unchecked Sendable {
    static let shared = Grants()
    private let lock = NSLock(); private var counts = [String:Int]()
    func update(_ url: URL, _ count: Int) {
        lock.lock(); defer { lock.unlock() }
        counts[url.lastPathComponent,default:0] += count
        precondition(counts[url.lastPathComponent]! >= 0)
    }
    func count(_ url: URL) -> Int { lock.lock(); defer { lock.unlock() }; return counts[url.lastPathComponent,default:0] }
}
extension URL {
    func startAccessingSecurityScopedResource()->Bool { Grants.shared.update(self,1);return true }
    func stopAccessingSecurityScopedResource() { Grants.shared.update(self,-1) }
}
enum ExternalDocumentKind {case appArchive, limited, unknown; var guidance:String {self == .limited ? "limited" : "wrong file"} }
enum ExternalDocument {
    static func recognize(_ file: URL) async -> ExternalDocumentKind {
        precondition(Grants.shared.count(file) == 1)
        try? await Task.sleep(nanoseconds:file.lastPathComponent == "slow" ? 15_000_000_000 : 100_000)
        return file.lastPathComponent == "bad" ? .unknown : .appArchive
    }
}
enum DiagnosticReason: Error {case userCancelled,libraryUnavailable,failed
    var summary:String { String(describing:self) }
    var summaryAndNextStep:String { summary }
    static func failure(_ error: Error) -> Self { (error as? Self) ?? .failed }
}
@MainActor final class LibraryAccess { static let shared=LibraryAccess(); var ready=true }
@MainActor final class DownloadManager {
    static let shared=DownloadManager()
    var jobs=[String]()
    func startArchive(from url: URL,id:String)->URL { jobs.append(url.lastPathComponent);return url }
    func importArchive(_ url: URL, completion: @escaping @MainActor(Error?)->Void) {
        Task { @MainActor in
            try? await Task.sleep(nanoseconds:1_000_000)
            precondition(Grants.shared.count(url)==1)
            completion(url.lastPathComponent == "latefail" ? DiagnosticReason.failed : nil)
        }
    }
}
@main struct ModelTest {
    @MainActor static func main() async throws {
        let s = LibraryFileImport.shared
        let urls=["good","bad","latefail"].map { URL(fileURLWithPath:"/fixture/"+$0) }
        s.receive(.success(urls))
        precondition(s.batch?.total==3 && s.busy)
        for url in urls { precondition(Grants.shared.count(url)==1) } // before any async hop
        s.receive(.success([urls[0]])) // duplicate while active must not reimport
        try await wait(s)
        precondition(s.batch?.completed==3 && s.batch?.imported==1 && s.batch?.issues.compactMap(\.file)==["bad","latefail"])
        precondition(DownloadManager.shared.jobs==["good","latefail"])
        for url in urls { precondition(Grants.shared.count(url)==0) }
        s.clear(); s.receive(.failure(DiagnosticReason.userCancelled)); precondition(s.batch==nil)
        s.receive(.failure(DiagnosticReason.failed)); precondition(s.batch?.issues.first?.reason=="failed")
        let slow=URL(fileURLWithPath:"/slow")
        s.receive(.success([slow,urls[0]])); s.cancelReading()
        try await wait(s); precondition(s.batch?.stopped==true && s.batch?.completed==0)
        precondition(Grants.shared.count(slow)==0 && Grants.shared.count(urls[0])==0)
        s.receive(.success(Array(repeating:urls[0],count:33))); precondition(s.batch?.issues.first?.reason=="limited" && Grants.shared.count(urls[0])==0)
        LibraryAccess.shared.ready=false
        s.receive(.success([urls[0]])); try await wait(s)
        precondition(s.batch?.imported==0 && s.batch?.issues.first?.reason=="libraryUnavailable")
        print("PASS 3-source mixed result, synchronous balanced lease through asynchronous import, duplicate delivery, cancel/reopen, provider error, mid-recognition cancellation, 32-source bound, store unavailable.")
    }
    @MainActor static func wait(_ state: LibraryFileImport) async throws {
        for _ in 0..<3000 {
            if !state.busy {return}
            try await Task.sleep(nanoseconds:1_000_000)
        }
        preconditionFailure("timeout")
    }
}
