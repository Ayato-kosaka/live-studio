import Foundation
import LiveCore

/// 顔を探す用に、絵の一部を縮めて CPU に戻す仕事。
public struct SheetJob: Sendable {
    public struct Cell: Sendable {
        /// 升の中の位置（左上が (0, 0)）→ 絵の中の位置。
        public var uv: Affine
        /// 上から何行目に置くか。
        public var row: Int
        public var size: Int
    }

    /// 1度に頼む行の上限。
    public static let maxRows = FaceSheet.maxRows

    public var image: any MediaImage
    public var cells: [Cell]
    public var rows: Int
}

/// カメラの絵から顔を探し続ける。
///
/// 毎秒15回ほど、顔のまわりだけを 256 画素の正方形に縮めて GPU から読み、別の列でモデルにかける。読むのも待たない。
/// 届いた結果は `FaceTracker` が毎コマの位置に直す。小さい絵は、調べ終わったら捨てる。保存も送信もしない。
/// 描く列（`queue`）の上だけで使う。
final class FaceScout: @unchecked Sendable {
    /// 顔が映っているあいだ、ほかの顔を探す間隔。
    private static let searchNs: Int64 = 700_000_000
    /// コマの間隔の揺れで1コマ見送らないように。
    private static let slackNs: Int64 = 8_000_000
    /// 1枚を調べているあいだに、次の1枚を読んでおける。
    private static let maxPending = 2

    /// 何の絵を追っているか。替わったら、前の顔の位置は使えない。
    private struct Subject: Equatable {
        var facing: CameraFacing
        var shape: SourceShape
    }

    /// モデルの持ち主。`FaceParts.queue` の上だけで触る。
    private final class Bench: @unchecked Sendable {
        var reader: FaceReader?
        var isClosed = false
    }

    /// 網が読めなければ nil。顔の補正だけをあきらめて配信を続ける。
    let mesh: FaceMesh?
    private let parts: FaceParts
    private let renderer: any VideoRenderer
    private let queue: any WorkQueue
    private let bench = Bench()
    private var tracker: FaceTracker?
    private var subject: Subject?
    /// 前の絵を調べた結果を、いまのものと取り違えないための番号。
    private var subjectId = 0
    private var pending = 0
    /// モデルを動かせない端末では、顔の補正だけをあきらめて配信を続ける。
    private var broken = false
    private var lastNs: Int64?
    private var lastSearchNs: Int64?
    /// 次に探す区切り（`Roi.sections`）。
    private var section = 0

    init(_ parts: FaceParts, renderer: any VideoRenderer, queue: any WorkQueue) {
        self.parts = parts
        self.renderer = renderer
        self.queue = queue
        mesh = try? FaceMesh(Data(contentsOf: parts.directory.appending(path: "mesh.bin")))
    }

    deinit {
        // モデルは、使っていた列の上で手放す。
        parts.queue.post { [bench] in
            bench.isClosed = true
            bench.reader = nil
        }
    }

    /// `image` の、`atNs` のコマにいる顔。
    func look(_ image: any MediaImage, _ shape: SourceShape, _ facing: CameraFacing, atNs: Int64, perSec: Int) -> [FaceView] {
        let next = Subject(facing: facing, shape: shape)
        if next != subject {
            subject = next
            subjectId += 1
            tracker = mesh.map { FaceTracker($0) }
            lastSearchNs = nil
            section = 0
        }
        guard var tracker else { return [] }
        // 速く動いているあいだだけ、倍の回数で追う。
        let rate = Int64(tracker.isHurried ? perSec * 2 : perSec)
        let due = lastNs.map { atNs - $0 >= 1_000_000_000 / rate - Self.slackNs } ?? true
        if due, !broken, pending < Self.maxPending { shoot(image, ViewSpace(shape), tracker, atNs) }
        let faces = tracker.frame(atNs)
        self.tracker = tracker
        return faces
    }

    private func shoot(_ image: any MediaImage, _ space: ViewSpace, _ tracker: FaceTracker, _ atNs: Int64) {
        let faces = tracker.requests(FaceSheet.maxFaces)
        let every = tracker.count == 0 ? 0 : Self.searchNs
        let search = tracker.count < FaceSheet.maxFaces && (lastSearchNs.map { atNs - $0 >= every } ?? true)
        if faces.isEmpty, !search { return }
        lastNs = atNs
        var sheet = FaceSheet(atNs: atNs, faces: faces)
        if search {
            lastSearchNs = atNs
            let sections = Roi.sections(space.width, space.height)
            sheet.searched = sections[section % sections.count]
            section += 1
        }
        func cell(_ roi: Roi, _ row: Int, _ size: Int) -> SheetJob.Cell { .init(uv: space.toImage.after(roi.place), row: row, size: size) }
        var cells = faces.enumerated().map { cell($1.roi, $0 * FaceNetShape.meshSize, FaceNetShape.meshSize) }
        if let searched = sheet.searched { cells.append(cell(searched, faces.count * FaceNetShape.meshSize, FaceNetShape.detectSize)) }
        pending += 1
        let id = subjectId
        renderer.read(SheetJob(image: image, cells: cells, rows: sheet.rows)) { [weak self, bench, parts, queue, sheet] pixels in
            guard let pixels else { return queue.post { [weak self] in self?.pending -= 1 } }
            parts.queue.post { [weak self] in
                if bench.isClosed { return }
                let found = Result { () throws -> FaceReport in
                    let reader = try bench.reader ?? FaceReader(parts.openNets(parts.directory))
                    bench.reader = reader
                    return try reader.read(sheet, pixels)
                }
                queue.post { [weak self] in self?.accept(found, id) }
            }
        }
    }

    private func accept(_ found: Result<FaceReport, any Error>, _ id: Int) {
        pending -= 1
        switch found {
        case .success(let report): if id == subjectId { tracker?.accept(report) }
        case .failure: broken = true
        }
    }
}

extension Roi {
    /// 切り抜きの中の位置（左上が (0, 0)）→ 立てた元の絵。
    var place: Affine {
        let (c, s) = (cos(angle) * size, sin(angle) * size)
        let corner = at(0, 0)
        return Affine(ax: c, bx: -s, cx: corner.x, ay: s, by: c, cy: corner.y)
    }
}
