// swift-tools-version: 6.2
import PackageDescription

// RTMP(S) の送信と、外部カメラの受信。通信そのもの（`ByteChannel`）だけを差し替えられるので、
// 手順・再接続・捨て方は Linux で本物の受信サーバーを相手に試験できる。
let package = Package(
    name: "LiveStream",
    platforms: [.iOS(.v18), .macOS(.v15)],
    products: [
        .library(name: "LiveStream", targets: ["LiveStream"]),
        // 試験だけに使う。アプリには入れない。
        .library(name: "LiveStreamTesting", targets: ["LiveStreamTesting"]),
    ],
    dependencies: [
        .package(path: "../LiveCore"),
    ],
    targets: [
        .target(name: "LiveStream", dependencies: ["LiveCore"]),
        // POSIX のソケットの通信・回線を細くする中継・ffmpeg の受信サーバーと素材。
        .target(name: "LiveStreamTesting", dependencies: ["LiveStream", "LiveCore"]),
        .testTarget(name: "LiveStreamTests", dependencies: ["LiveStream", "LiveStreamTesting", "LiveCore", .product(name: "LiveCoreTesting", package: "LiveCore")]),
    ],
    swiftLanguageModes: [.v6]
)
