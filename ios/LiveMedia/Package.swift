// swift-tools-version: 6.2
import PackageDescription

// 撮影・合成・符号化・音・録画。
// - LiveMediaCore: 判断と計算。Apple の枠組みに触らず、Linux で試験する
// - LiveMedia: AVFoundation・Metal・VideoToolbox に触る薄い層。Apple の環境でだけ中身がある
// - LiveMediaBroadcast: 端末の画面を撮る拡張（ios/Broadcast）の中身。拡張に許されるメモリが少ないので、カメラと合成は持ち込まない
// - LiveMediaParts: 上の2つが共に使う、符号化器と仕事の列
let package = Package(
    name: "LiveMedia",
    platforms: [.iOS(.v18), .macOS(.v15)],
    products: [
        .library(name: "LiveMediaCore", targets: ["LiveMediaCore"]),
        .library(name: "LiveMedia", targets: ["LiveMedia"]),
        .library(name: "LiveMediaBroadcast", targets: ["LiveMediaBroadcast"]),
        // LiveFace の試験が、映像の1枚を作って読むため。
        .library(name: "LiveMediaParts", targets: ["LiveMediaParts"]),
    ],
    dependencies: [
        .package(path: "../LiveCore"),
        .package(path: "../LiveStream"),
    ],
    targets: [
        .target(name: "LiveMediaCore", dependencies: ["LiveCore", "LiveStream"]),
        .target(name: "LiveMediaParts", dependencies: ["LiveMediaCore", "LiveCore", "LiveStream"]),
        .target(name: "LiveMedia", dependencies: ["LiveMediaCore", "LiveMediaParts", "LiveCore", "LiveStream"], exclude: ["Shaders/Look.h"],
                resources: [.process("Shaders")]),
        .target(name: "LiveMediaBroadcast", dependencies: ["LiveMediaCore", "LiveMediaParts", "LiveCore", "LiveStream"]),
        .testTarget(name: "LiveMediaCoreTests", dependencies: [
            "LiveMediaCore", "LiveMediaParts", "LiveCore", "LiveStream",
            .product(name: "LiveCoreTesting", package: "LiveCore"),
            .product(name: "LiveStreamTesting", package: "LiveStream"),
        ]),
        // Apple の枠組みに触る部品を、シミュレーターで動かす試験。Linux では中身が無い。
        .testTarget(name: "LiveMediaTests", dependencies: ["LiveMedia", "LiveMediaCore", "LiveMediaParts", "LiveCore", "LiveStream"]),
        // Shaders の .metal をそのまま CPU で動かして、合成と顔の補正の計算を試験する。
        .target(
            name: "ShaderHarness", path: "Tests/ShaderHarness", exclude: ["shim"], cxxSettings: [.headerSearchPath("shim")],
            linkerSettings: [.linkedLibrary("z")]
        ),
        .testTarget(name: "ShaderTests", dependencies: [
            "ShaderHarness", "LiveMediaCore", "LiveCore", .product(name: "LiveCoreTesting", package: "LiveCore"),
        ]),
    ],
    swiftLanguageModes: [.v6],
    cxxLanguageStandard: .cxx17
)
