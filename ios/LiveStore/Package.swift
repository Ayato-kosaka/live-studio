// swift-tools-version: 6.2
import PackageDescription

// 端末の中のデータベース（SQLite）。表は `testdata/db/*.sql` のとおりで、Android と同じ。
// OS に入っている SQLite を直に呼ぶ（部品を足さない。比べた結果は docs/decisions.md）。
let package = Package(
    name: "LiveStore",
    platforms: [.iOS(.v18), .macOS(.v15)],
    products: [
        .library(name: "LiveStore", targets: ["LiveStore"]),
    ],
    dependencies: [
        .package(path: "../LiveCore"),
    ],
    targets: [
        .systemLibrary(name: "CSQLite", providers: [.apt(["libsqlite3-dev"])]),
        .target(name: "LiveStore", dependencies: ["CSQLite", "LiveCore"]),
        .testTarget(name: "LiveStoreTests", dependencies: [
            "LiveStore", .product(name: "LiveCoreTesting", package: "LiveCore"),
        ]),
    ],
    swiftLanguageModes: [.v6]
)
