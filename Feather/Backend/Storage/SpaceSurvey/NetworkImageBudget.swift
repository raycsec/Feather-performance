import Foundation

enum NetworkImageBudget {
    static let key="Feather.PrivateImageCacheMiB-v1"
    static let options=[64,128,256,500,1024]
    static func clamped(_ n:Int)->Int {options.contains(n) ? n : 500}
    static var limit:Int {clamped(UserDefaults.standard.integer(forKey:key)) * 1024 * 1024}
}

#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
enum ResponseCacheCleanup {
    // Precisely the chosen provider only. No HTTPCookieStorage, URLCredentialStorage,
    // alternate URLSession, transfer inbox or private SQLite directory traversal.
    static func clear(_ provider:URLCache) {provider.removeAllCachedResponses()}
}
