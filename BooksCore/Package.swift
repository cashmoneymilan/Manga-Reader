// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "BooksCore",
    platforms: [.iOS(.v18), .macOS(.v15)],
    products: [.library(name: "ShelfCore", targets: ["ShelfCore"]),
               .library(name: "ShelfKit", targets: ["ShelfKit"])],
    dependencies: [.package(url: "https://github.com/weichsel/ZIPFoundation.git", from: "0.9.19")],
    targets: [
        .target(name: "ShelfCore"),
        .target(name: "ShelfKit", dependencies: ["ShelfCore", "ZIPFoundation"], resources: [.copy("reader.js")])
    ]
)
