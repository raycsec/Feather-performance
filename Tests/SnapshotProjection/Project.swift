// Test harness: production operation against the native snapshot C library.
import Foundation

@main struct Project {
	static func main() async {
		let a = CommandLine.arguments
		guard a.count == 7, let id = UUID(uuidString: a[2]) else { fatalError("invalid test arguments") }
		let target = URL(fileURLWithPath: a[5], isDirectory: true)
		do {
			let app = try await SnapshotProjection.publish(store: URL(fileURLWithPath: a[1], isDirectory: true),
				id: id, appName: a[3], generation: a[4], target: target,
				markerName: ".candidate", cancelled: { a[6] == "cancel" })
			precondition(app == target.appendingPathComponent(a[3], isDirectory: true))
			print("published")
		} catch SnapshotProjectionError.requiresInspection { print("inspect")
		} catch SnapshotProjectionError.invalidPackage { print("invalid")
		} catch is CancellationError { print("cancelled")
		} catch let error as NSError { print("\(error.domain):\(error.code)") }
	}
}
