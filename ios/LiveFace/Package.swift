// swift-tools-version: 6.2
import PackageDescription

// 顔の点を取るモデルを、LiteRT（Apache-2.0）の CPU で動かす。
// 配布物が iOS 用だけなので、Linux でも試験する LiveMedia と分ける。判断と計算は LiveMediaCore が持ち、ここは動かすだけ。
let package = Package(
    name: "LiveFace",
    platforms: [.iOS(.v18)],
    products: [.library(name: "LiveFace", targets: ["LiveFace"])],
    dependencies: [
        .package(path: "../LiveCore"),
        .package(path: "../LiveMedia"),
    ],
    targets: [
        // google-ai-edge/LiteRT の公開版。Android の litert と同じ版。通信する部品は入っていない（docs/beauty.md 7章）。
        // 版と取り寄せ方は tools/ios-parts.sh（xcodegen が呼ぶ）。
        .binaryTarget(name: "TensorFlowLiteC", path: "Vendor/TensorFlowLiteC.xcframework"),
        .target(
            name: "LiveFace", dependencies: ["TensorFlowLiteC", .product(name: "LiveMediaCore", package: "LiveMedia")],
            linkerSettings: [.linkedLibrary("c++"), .linkedFramework("CoreFoundation")]
        ),
        // シミュレーターで、アプリと同じ道すじ（LiteRT → 追跡 → Metal）を動かし、Android の出来上がりと比べる。
        .testTarget(name: "LiveFaceTests", dependencies: [
            "LiveFace", .product(name: "LiveCore", package: "LiveCore"),
            .product(name: "LiveMedia", package: "LiveMedia"),
            .product(name: "LiveMediaCore", package: "LiveMedia"),
            .product(name: "LiveMediaParts", package: "LiveMedia"),
        ]),
    ],
    swiftLanguageModes: [.v6]
)
