import Foundation

/// 保存した場面が読めない・形が壊れている。文に秘密（ウィジェットの URL）を入れない。
public struct SceneFormatError: Error, Equatable, CustomStringConvertible {
    public let description: String

    init(_ description: String) {
        self.description = description
    }
}

/// 場面の保存と読み込み。壊れた場面を保存しない・読み込まないよう、両方で `validate` を通す。
public enum SceneCodec {
    public static let version = 1

    /// ウィジェットは1枚ごとに熱と電池を使うので、枚数に上限を置く（F-07）。
    public static let maxWidgets = 3
    public static let maxWidgetFps = 15
    public static let maxLayers = 50

    public static func encode(_ collection: SceneCollection) throws -> Data {
        try validate(collection)
        return try LiveCasterJSON.encode(collection)
    }

    /// 壊れている、または新しい版のアプリが保存したものは `SceneFormatError` を投げる。呼ぶ側は元の保存を消さずに残す。
    public static func decode(_ json: Data) throws -> SceneCollection {
        struct Version: Decodable { let version: Int? }

        let collection: SceneCollection
        do {
            guard let found = try LiveCasterJSON.decode(Version.self, from: json).version else {
                throw SceneFormatError("版が書かれていない")
            }
            if found > version { throw SceneFormatError("新しい版（\(found)）で保存された場面") }
            collection = try LiveCasterJSON.decode(SceneCollection.self, from: json)
        } catch let error as SceneFormatError {
            throw error
        } catch {
            // 元の失敗には JSON の一部（ウィジェットの URL）が入りうるので、引き継がない。
            throw SceneFormatError("場面の形が正しくない")
        }
        try validate(collection)
        return collection
    }

    public static func validate(_ collection: SceneCollection) throws {
        try check(!collection.scenes.isEmpty, "場面が1つも無い")
        try check(isDistinct(collection.scenes.map(\.id)), "場面の ID が重なっている")
        try check(collection.active != nil, "使う場面が見つからない")
        for scene in collection.scenes { try validate(scene) }
    }

    public static func validate(_ scene: Scene) throws {
        func count(_ matches: (Layer) -> Bool) -> Int { scene.layers.count(where: matches) }

        try check(!isBlank(scene.id), "場面の ID が空")
        try check(scene.layers.count <= maxLayers, "置けるのは \(maxLayers) 個まで")
        try check(isDistinct(scene.layers.map(\.id)), "貼り付けの ID が重なっている")
        try check(count { if case .camera = $0 { true } else { false } } <= 1, "主のカメラは1つまで")
        try check(count { if case .cameraPip = $0 { true } else { false } } <= 1, "小窓は1つまで")
        try check(count { if case .widget = $0 { true } else { false } } <= maxWidgets, "ウィジェットは \(maxWidgets) 枚まで")
        for layer in scene.layers { try validate(layer) }
    }

    private static func validate(_ layer: Layer) throws {
        let f = layer.frame
        try check(!isBlank(layer.id), "貼り付けの ID が空")
        try check([f.x, f.y, f.width, f.height, f.rotationDeg].allSatisfy(\.isFinite), "置き場所が数でない")
        try check(f.width > 0 && f.height > 0, "大きさが 0 以下")
        try check((0...1).contains(layer.opacity), "濃さは 0〜1")
        switch layer {
        case .camera:
            break
        case .cameraPip(let l):
            try check((0...1).contains(l.cornerRadius), "角の丸みは 0〜1")
        case .image(let l):
            try validate(asset: l.assetId)
        case .text(let l):
            try validate(l.style)
        case .clock(let l):
            try check(!isBlank(l.pattern), "時計の書式が空")
            try validate(l.style)
        case .pinnedComment(let l):
            try validate(l.style)
        case .alert(let l):
            try check((1_000...60_000).contains(l.durationMs), "通知の長さは1〜60秒")
            try check((0...1).contains(l.soundVolume), "音量は 0〜1")
            if let asset = l.imageAssetId { try validate(asset: asset) }
            if let asset = l.soundAssetId { try validate(asset: asset) }
            try validate(l.style)
        case .widget(let l):
            try check(l.url.lowercased().hasPrefix("https://"), "ウィジェットの URL は https だけ")
            try check((1...1920).contains(l.pageWidth) && (1...1920).contains(l.pageHeight), "ウィジェットの大きさは 1920 まで")
            try check((1...maxWidgetFps).contains(l.maxFps), "ウィジェットの更新は毎秒 \(maxWidgetFps) 回まで")
        }
    }

    /// 素材の名前はファイル名としてそのまま使うので、置き場の外を指せないようにする。
    private static func validate(asset id: String) throws {
        let inside = !id.unicodeScalars.contains { $0 == "/" || $0 == "\\" } && id.unicodeScalars.first != "."
        try check(!isBlank(id) && inside, "素材の名前が正しくない")
    }

    private static func validate(_ style: TextStyle) throws {
        try check(style.size > 0 && style.size <= 1, "文字の大きさは 0〜1")
        try check([style.color, style.outlineColor, style.backgroundColor].compactMap(\.self).allSatisfy(isColor), "色は #AARRGGBB")
    }

    private static func isColor(_ text: String) -> Bool {
        let bytes = Array(text.utf8)
        return bytes.count == 9 && bytes[0] == UInt8(ascii: "#") && bytes.dropFirst().allSatisfy { byte in
            switch byte {
            case UInt8(ascii: "0")...UInt8(ascii: "9"), UInt8(ascii: "a")...UInt8(ascii: "f"), UInt8(ascii: "A")...UInt8(ascii: "F"): true
            default: false
            }
        }
    }

    private static func isBlank(_ text: String) -> Bool {
        text.allSatisfy(\.isWhitespace)
    }

    private static func isDistinct(_ ids: [String]) -> Bool {
        Set(ids).count == ids.count
    }

    private static func check(_ ok: Bool, _ message: @autoclosure () -> String) throws {
        if !ok { throw SceneFormatError(message()) }
    }
}
