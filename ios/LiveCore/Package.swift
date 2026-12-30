// swift-tools-version: 6.2
import PackageDescription

// iPhone と Linux で同じものを動かす中核。Apple の枠組み（AVFoundation など）には依存しない。
// 画面・カメラ・符号化は ios/App が持ち、ここの型と判断を使う。
let package = Package(
    name: "LiveCore",
    // iOS 18 は iOS 17 と同じ機種（XS・XR 以降）で動くので、下限を上げても使えなくなる端末は無い。
    platforms: [.iOS(.v18), .macOS(.v15)],
    products: [
        .library(name: "LiveCore", targets: ["LiveCore"]),
        // ほかの Package の試験が、仮想の時刻と擬似の取得口を使うため。アプリには入れない。
        .library(name: "LiveCoreTesting", targets: ["LiveCoreTesting"]),
    ],
    targets: [
        .target(name: "LiveCore"),
        // 共有の試験データ（testdata/）の読み口・擬似の取得口・コメントの負荷。アプリには入れない。
        .target(name: "LiveCoreTesting", dependencies: ["LiveCore"]),
        // 仕様6章の負荷を実時間で流し、結果を Markdown で出す。
        .executableTarget(name: "chat-load", dependencies: ["LiveCore", "LiveCoreTesting"]),
        .testTarget(name: "LiveCoreTests", dependencies: ["LiveCore", "LiveCoreTesting"]),
    ],
    swiftLanguageModes: [.v6]
)
