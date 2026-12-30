// swift-tools-version: 6.2
import PackageDescription

// RTMP(S) の送信と、外部カメラの受信。通信そのもの（`ByteChannel`）だけを差し替えられるので、
// 手順・再接続・捨て方は Linux で本物の受信サーバーを相手に試験できる。
let package = Package(
    name: "LiveStream",
    platforms: [.iOS(.v18), .macOS(.v15)],
    products: [
        .library(name: "LiveStream", targets: ["LiveStream"]),
    ],
    dependencies: [
        .package(path: "../LiveCore"),
    ],
    targets: [
        .target(name: "LiveStream", dependencies: ["LiveCore"]),
        .testTarget(name: "LiveStreamTests", dependencies: ["LiveStream", "LiveCore"]),
    ],
    swiftLanguageModes: [.v6]
)
