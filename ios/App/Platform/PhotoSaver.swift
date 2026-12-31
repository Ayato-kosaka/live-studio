import Foundation
import Photos

/// 録画を「写真」に写す。頼む許可は「足すだけ」で、中を見る許可は求めない。
enum PhotoSaver {
    /// 結果の文を返す。
    static func save(_ files: [URL], as kind: PHAssetResourceType = .video) async -> String {
        guard [.authorized, .limited].contains(await PHPhotoLibrary.requestAuthorization(for: .addOnly)) else {
            return "端末の設定で、写真への追加を許可してください"
        }
        var saved = 0
        for file in files {
            let done: Void? = try? await PHPhotoLibrary.shared().performChanges {
                PHAssetCreationRequest.forAsset().addResource(with: kind, fileURL: file, options: nil)
            }
            if done != nil { saved += 1 }
        }
        return saved == files.count ? "写真に保存しました" : kind == .video ? "保存できない録画がありました" : "保存できませんでした。空き容量を確かめてください"
    }
}
