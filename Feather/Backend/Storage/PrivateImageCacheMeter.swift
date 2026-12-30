import Foundation
import Nuke

enum PrivateImageCacheMeter {
    // Provider disk statistics can require directory I/O. Do not enumerate
    // the provider's private files or block a SwiftUI redraw to obtain them.
    nonisolated static func size() async -> Int? {
        await Task.detached(priority:.utility) {
            (ImagePipeline.shared.configuration.dataCache as? DataCache)?.totalSize
        }.value
    }
}
