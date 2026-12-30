// swift-tools-version: 6.2
import PackageDescription

// 撮影・合成・符号化・音・録画。
// - LiveMediaCore: 判断と計算。Apple の枠組みに触らず、Linux で試験する
// - LiveMedia: AVFoundation・Metal・VideoToolbox に触る薄い層。Apple の環境でだけ中身がある
let package = Package(
    name: "LiveMedia",
    platforms: [.iOS(.v18), .macOS(.v15)],
    products: [
        .library(name: "LiveMediaCore", targets: ["LiveMediaCore"]),
        .library(name: "LiveMedia", targets: ["LiveMedia"]),
    ],
    dependencies: [
        .package(path: "../LiveCore"),
        .package(path: "../LiveStream"),
    ],
    targets: [
        .target(name: "LiveMediaCore", dependencies: ["LiveCore", "LiveStream"]),
        .target(name: "LiveMedia", dependencies: ["LiveMediaCore", "LiveCore", "LiveStream"], resources: [.process("Shaders")]),
        .testTarget(name: "LiveMediaCoreTests", dependencies: [
            "LiveMediaCore", "LiveCore", "LiveStream",
            .product(name: "LiveCoreTesting", package: "LiveCore"),
            .product(name: "LiveStreamTesting", package: "LiveStream"),
        ]),
        // Compose.metal をそのまま CPU で動かして、合成の計算を試験する。
        .target(name: "ShaderHarness", path: "Tests/ShaderHarness", exclude: ["shim"], cxxSettings: [.headerSearchPath("shim")]),
        .testTarget(name: "ShaderTests", dependencies: ["ShaderHarness", "LiveMediaCore", "LiveCore"]),
    ],
    swiftLanguageModes: [.v6],
    cxxLanguageStandard: .cxx17
)
