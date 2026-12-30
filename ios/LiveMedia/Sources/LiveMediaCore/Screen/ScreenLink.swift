import Foundation
import LiveCore

/// 端末の画面を撮る拡張（F-20）に頼む形。配信とそろえるので、裏ではそのまま流せる。
struct ScreenShape: Equatable, Sendable {
    var width: Int
    var height: Int
    var fps: Int
    var bitrateKbps: Int
    var codec: VideoCodec
    /// いまの場面に出ているか。出ていなければ、拡張はほとんど休む。
    var isShown: Bool
}

extension Scene {
    /// 外の映像が見えているか。
    func shows(_ source: FeedSource) -> Bool {
        layers.contains { if case .feed(let layer) = $0 { layer.source == source && layer.visible && layer.opacity > 0 } else { false } }
    }
}

/// アプリと拡張の待ち合わせの紙。2つの共有の置き場（App Group）に、配信のあいだだけ置く。
///
/// 拡張は別のプロセスで、アプリからは呼べない。拡張はこの紙を1秒ごとに読み、アプリがこの端末の中だけに開いた口へ映像を送る。
struct ScreenLink: Codable, Equatable, Sendable, CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    var port: Int
    /// ほかのアプリの映像を混ぜないための合言葉。配信ごとに作る。
    var key: String
    var width: Int
    var height: Int
    var fps: Int
    var bitrateKbps: Int
    var hevc: Bool
    var isShown: Bool

    init(port: Int, key: String, shape: ScreenShape) {
        self.port = port
        self.key = key
        width = shape.width
        height = shape.height
        fps = shape.fps
        bitrateKbps = shape.bitrateKbps
        hevc = shape.codec == .hevc
        isShown = shape.isShown
    }

    var shape: ScreenShape {
        ScreenShape(width: width, height: height, fps: fps, bitrateKbps: bitrateKbps, codec: hevc ? .hevc : .h264, isShown: isShown)
    }

    var description: String { "ScreenLink(\(port), \(shape))" }
    var debugDescription: String { description }
    var customMirror: Mirror { Mirror(self, children: ["port": port]) }

    private static func file(_ directory: URL) -> URL { directory.appendingPathComponent("screen-link.json") }

    func write(to directory: URL) throws { try JSONEncoder().encode(self).write(to: Self.file(directory), options: .atomic) }

    /// 無い・壊れている・あり得ない値なら nil。
    static func read(from directory: URL) -> ScreenLink? {
        guard let data = try? Data(contentsOf: file(directory)), let link = try? JSONDecoder().decode(ScreenLink.self, from: data),
              (1...65_535).contains(link.port), !link.key.isEmpty, (2...4_096).contains(link.width), (2...4_096).contains(link.height),
              (1...60).contains(link.fps), link.bitrateKbps > 0 else { return nil }
        return link
    }

    static func remove(from directory: URL) { try? FileManager.default.removeItem(at: file(directory)) }
}

/// 拡張の決まった名前。アプリの識別子から作るので、名前を替えてもずれない。
public enum ScreenShare {
    /// 拡張の識別子の、アプリの識別子の後ろに付く部分。
    public static let extensionSuffix = ".broadcast"

    /// アプリと拡張の共有の置き場の名前。どちらの識別子から呼んでも同じ。
    public static func groupId(bundleId: String) -> String {
        "group." + (bundleId.hasSuffix(extensionSuffix) ? String(bundleId.dropLast(extensionSuffix.count)) : bundleId)
    }
}

/// 端末を横にしても、画面の絵は縦の並びのまま届く。どちらへ回せば正しい向きになるか。
public enum ScreenTurn {
    /// `exif` は、絵に付いてくる向きの番号（1・3・6・8）。返すのは時計回りの角度。
    public static func degrees(exif: Int) -> Int {
        switch exif {
        case 3: 180
        case 6: 90
        case 8: 270
        default: 0
        }
    }
}
