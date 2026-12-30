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
    public static let maxPlaylistItems = 20
    /// 映像に重ねるコメントの件数。これより多いと、ほかの絵が隠れて読めない。
    public static let maxComments = 10
    /// 読み取れる粗さの QR に収まる長さ（UTF-8 のバイト数）。
    public static let maxQrBytes = 500
    public static let maxStrokes = 200
    /// 絵1枚の点の合計。場面の保存がふくらみすぎないように。
    public static let maxStrokePoints = 20_000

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
        if let opening = collection.opening {
            try check(collection.scenes.contains { $0.id == opening.sceneId }, "オープニングの場面が見つからない")
            try check((1_000...600_000).contains(opening.durationMs), "オープニングの長さは1秒〜10分")
        }
    }

    public static func validate(_ scene: Scene) throws {
        func count(_ matches: (Layer) -> Bool) -> Int { scene.layers.count(where: matches) }

        try check(!isBlank(scene.id), "場面の ID が空")
        try check(scene.layers.count <= maxLayers, "置けるのは \(maxLayers) 個まで")
        try check(isDistinct(scene.layers.map(\.id)), "貼り付けの ID が重なっている")
        try check(count { if case .camera = $0 { true } else { false } } <= 1, "主のカメラは1つまで")
        try check(count { if case .cameraPip = $0 { true } else { false } } <= 1, "小窓は1つまで")
        try check(count { if case .widget = $0 { true } else { false } } <= maxWidgets, "ウィジェットは \(maxWidgets) 枚まで")
        try check(count { if case .playlist = $0 { true } else { false } } <= 1, "動画は1つまで")
        try check(count { if case .comments = $0 { true } else { false } } <= 1, "コメントの表示は1つまで")
        try check(count { if case .captions = $0 { true } else { false } } <= 1, "字幕は1つまで")
        try check(count { if case .drawing = $0 { true } else { false } } <= 1, "お絵描きは1つまで")
        let feeds = scene.layers.compactMap { if case .feed(let l) = $0 { l.source.rawValue } else { nil } }
        try check(isDistinct(feeds), "同じ外の映像は1つまで")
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
            try validate(hideAfterMs: l.hideAfterMs)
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
        case .feed(let l):
            try check((0...1).contains(l.cornerRadius), "角の丸みは 0〜1")
        case .playlist(let l):
            try check((1...maxPlaylistItems).contains(l.assetIds.count), "並べられるのは1〜\(maxPlaylistItems) 個")
            for asset in l.assetIds { try validate(asset: asset) }
            try check((0...1).contains(l.volume), "音量は 0〜1")
            try check((1_000...600_000).contains(l.stillMs), "画像を出す長さは1秒〜10分")
        case .qr(let l):
            try check(!isBlank(l.content), "QR の中身が空")
            try check(l.content.utf8.count <= maxQrBytes, "QR の中身が長すぎる")
            try check([l.color, l.backgroundColor].allSatisfy(isColor), "色は #AARRGGBB")
        case .comments(let l):
            try check((1...maxComments).contains(l.maxCount), "重ねるコメントは \(maxComments) 件まで")
            try validate(hideAfterMs: l.hideAfterMs)
            try validate(l.style)
        case .captions(let l):
            try validate(l.style)
        case .drawing(let l):
            try check(l.strokes.count <= maxStrokes, "線は \(maxStrokes) 本まで")
            try check(l.strokes.reduce(0) { $0 + $1.points.count / 2 } <= maxStrokePoints, "線の点が多すぎる")
            for stroke in l.strokes { try validate(stroke) }
        }
    }

    private static func validate(_ stroke: Stroke) throws {
        try check(!stroke.points.isEmpty && stroke.points.count.isMultiple(of: 2), "線の点は x・y の組")
        try check(stroke.points.allSatisfy(\.isFinite), "線の点が数でない")
        try check(stroke.width > 0 && stroke.width <= 0.2, "線の太さは 0〜0.2")
        try check(isColor(stroke.color), "色は #AARRGGBB")
    }

    private static func validate(hideAfterMs ms: Int64?) throws {
        try check(ms.map { (1_000...600_000).contains($0) } ?? true, "消えるまでの長さは1秒〜10分")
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
