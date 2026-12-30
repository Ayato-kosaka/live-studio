// swift-tools-version: 6.2
import PackageDescription

// アプリの中身のうち、Apple の枠組みに触らないもの全部: 配信の進行・設定と記録の保存・場面の編集・画面の状態と言葉。
// SwiftUI の画面・ログイン画面・鍵の置き場・端末の見張りは ios/App が持ち、ここの口（protocol）を満たして渡す。
// こう分けておくと、進行の判断と画面の言葉を Linux で試験できる。
let package = Package(
    name: "LiveApp",
    platforms: [.iOS(.v18), .macOS(.v15)],
    products: [
        .library(name: "LiveApp", targets: ["LiveApp"]),
    ],
    dependencies: [
        .package(path: "../LiveCore"),
        .package(path: "../LiveMedia"),
        .package(path: "../LiveStore"),
        .package(path: "../LiveStream"),
    ],
    targets: [
        .target(name: "LiveApp", dependencies: [
            "LiveCore", "LiveStore", "LiveStream", .product(name: "LiveMediaCore", package: "LiveMedia"),
        ]),
        .testTarget(name: "LiveAppTests", dependencies: [
            "LiveApp", .product(name: "LiveCoreTesting", package: "LiveCore"), .product(name: "LiveStreamTesting", package: "LiveStream"),
        ]),
    ],
    swiftLanguageModes: [.v6]
)
