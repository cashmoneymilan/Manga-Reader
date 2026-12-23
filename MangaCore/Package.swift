// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "MangaCore",
    platforms: [.iOS(.v18), .macOS(.v15)],
    products: [.library(name: "MangaCore", targets: ["MangaCore"]),
               .library(name: "MangaKit", targets: ["MangaKit"])],
    dependencies: [.package(url: "https://github.com/scinfu/SwiftSoup.git", from: "2.7.0")],
    targets: [
        .target(name: "MangaCore", dependencies: ["SwiftSoup"]),
        .target(name: "MangaKit", dependencies: ["MangaCore"]),
        .testTarget(name: "MangaCoreTests", dependencies: ["MangaCore", "MangaKit"])
    ]
)
