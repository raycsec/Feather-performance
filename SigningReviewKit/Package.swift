// swift-tools-version: 5.8
import PackageDescription
let package = Package(name: "SigningReviewKit", platforms: [.iOS(.v16), .macOS(.v13)],
    products: [.library(name: "PublicSigningMetadata", targets: ["PublicSigningMetadata"])],
    dependencies: [.package(url: "https://github.com/krzyzanowskim/OpenSSL", exact: "3.3.3001")],
    targets: [.target(name: "PublicSigningMetadata", dependencies: [.product(name: "OpenSSL", package: "OpenSSL")])])
