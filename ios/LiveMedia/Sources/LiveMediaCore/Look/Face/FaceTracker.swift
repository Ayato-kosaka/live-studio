import Foundation

/// いま描くための顔1つ。`points` は顔の中の長さ（`ShapeField` と同じ。顔の幅が 1、傾きを戻したあと）。
struct FaceView: Sendable {
    let id: Int
    /// 顔の中心・大きさ（顔の幅）・傾き。立てた元の絵の画素とラジアン。
    var center = SIMD2<Float>.zero
    var size: Float = 1
    var roll: Float = 0
    var points: [SIMD3<Float>]
    var pose: HeadPose
    /// 効かせてよい割合。見つけたとき・見失ったときに、ゆっくり変わる。
    var strength: Float = 0
    var skin: SIMD3<Float>
    var lip: SIMD3<Float>
    /// 唇が見えている割合。手などで隠れると 0 へ。
    var lipVisible: Float = 1
    /// 前髪などに隠れていない割合。絵の左側・右側。
    var eyesVisible = SIMD2<Float>(1, 1)

    /// 立てた元の絵 → 顔の中。
    func local(_ p: SIMD2<Float>) -> SIMD2<Float> { (p - center).turned(-roll) / size }

    /// 顔の中 → 立てた元の絵。
    func view(_ p: SIMD2<Float>) -> SIMD2<Float> { center + p.turned(roll) * size }

    /// 顔の中 → 立てた元の絵。
    var place: Affine {
        let (c, s) = (cos(roll) * size, sin(roll) * size)
        return Affine(ax: c, bx: -s, cx: center.x, ay: s, by: c, cy: center.y)
    }
}

/// 毎秒15回ほどの検出を、毎コマの顔の位置に直す。
///
/// 頭ごと動くぶん（位置・大きさ・傾き）と、表情で変わる形を分けて持つ。頭の動きは、検出が届くまでの遅れぶんを先へ延ばし、
/// 形は少し遅れてよいのでなめらかさを優先する。描く列の上だけで使う。
struct FaceTracker {
    private struct Track {
        var view: FaceView
        var rigid = OneEuro<SIMD4<Float>>(minCutoffHz: rigidCutoffHz, beta: rigidBeta, speedCutoffHz: 15)
        var shape = OneEuro<SIMD3<Float>>(minCutoffHz: shapeCutoffHz, beta: shapeBeta)
        var raw: [SIMD3<Float>]
        var measuredNs: Int64?
        var shownNs: Int64?
        /// 位置を割る長さ（はじめて見たときの顔の幅）。毎回の大きさで割ると、大きさの揺れが位置に移る。
        var unit: Float
        /// 頭を傾けて ±180° をまたいでも続くようにする。
        var turns: Float = 0
        var lost = false
        var lipBase: SIMD2<Float>
        var lipTarget: Float = 1
        /// いま出している位置・大きさ・傾きと、新しい検出との食い違いの残り。
        var shown = SIMD4<Float>.zero
        var jump = SIMD4<Float>.zero
        var corrected = false

        var roi: Roi { Roi(around: raw) }

        /// 最後に点を取ってからの秒。
        func age(_ atNs: Int64) -> Float { Float(atNs - (measuredNs ?? atNs)) / 1e9 }

        func isStale(_ atNs: Int64) -> Bool { lost || age(atNs) > maxGapSec }
    }

    private let mesh: FaceMesh
    private var tracks: [Track] = []
    private var nextId = 1
    /// 新しく見つかって、まだ点を取っていない顔。
    private(set) var candidates: [Roi] = []

    init(_ mesh: FaceMesh) { self.mesh = mesh }

    var count: Int { tracks.count { !$0.lost } }

    /// どれかの顔が速く動いているか（1秒に顔の幅の半分より速く）。
    var isHurried: Bool {
        tracks.contains { track in !track.lost && track.rigid.speed.first.map { length(SIMD2($0.x, $0.y)) > 0.5 } == true }
    }

    /// 次に点を取る場所。見えている顔、新しい顔の順。負の番号は新しい顔。
    func requests(_ limit: Int) -> [(id: Int, roi: Roi)] {
        let known = tracks.filter { !$0.lost }.map { (id: $0.view.id, roi: $0.roi) }
        let fresh = candidates.enumerated().map { (id: -($0.offset + 1), roi: $0.element) }
        return Array((known + fresh).prefix(limit))
    }

    mutating func accept(_ report: FaceReport) {
        candidates = []
        for sample in report.samples {
            let index = tracks.firstIndex { $0.view.id == sample.trackId }
            guard sample.presence >= Self.minPresence, looksRight(sample.points) else {
                if let index { tracks[index].lost = true }
                continue
            }
            let roi = Roi(around: sample.points)
            // 2つの追跡が同じ顔に寄ったら、先にあった方だけを残す。
            if let twin = tracks.indices.first(where: { $0 != index && !tracks[$0].lost && roi.isSameFace(as: tracks[$0].roi) }) {
                guard let index else { continue }
                if tracks[twin].view.id < tracks[index].view.id {
                    tracks[index].lost = true
                    continue
                }
            }
            if let i = index ?? revive(roi) {
                update(&tracks[i], sample, report.atNs)
            } else {
                tracks.append(start(sample, report.atNs))
            }
        }
        if let boxes = report.boxes {
            candidates = boxes.map(\.roi).filter { roi in !tracks.contains { !$0.lost && roi.isSameFace(as: $0.roi) } }
        }
    }

    /// 見失ってすぐ同じ所に出た顔は、同じ人として続ける。消えかけた効果が一度消えてから付き直さないように。
    private mutating func revive(_ roi: Roi) -> Int? {
        guard let i = tracks.firstIndex(where: { $0.lost && roi.isSameFace(as: $0.roi) }) else { return nil }
        tracks[i].lost = false
        tracks[i].rigid.reset()
        tracks[i].shape.reset()
        return i
    }

    /// 点の並びが顔の形をしているか。手で隠れたときなどに、点だけがつぶれて返ることがある。
    private func looksRight(_ points: [SIMD3<Float>]) -> Bool {
        let pose = HeadPose(fitting: points, to: mesh)
        guard pose.scale > 0 else { return false }
        let sum = FacePoint.rigid.reduce(Float(0)) { sum, i in
            let d = (points[i].xy - pose.map(mesh.shape[i])) / pose.scale
            return sum + (d * d).sum()
        }
        return (sum / Float(FacePoint.rigid.count)).squareRoot() < Self.maxMisfitCm
    }

    private mutating func start(_ sample: FaceSample, _ atNs: Int64) -> Track {
        let pose = HeadPose(fitting: sample.points, to: mesh)
        let colors = sample.colors
        var view = FaceView(id: nextId, points: sample.points, pose: pose, skin: colors.skin, lip: colors.lip)
        view.eyesVisible = Self.visible(colors)
        nextId += 1
        var track = Track(view: view, raw: sample.points, unit: pose.scale * Self.faceWidthCm, lipBase: Self.lipTone(colors))
        update(&track, sample, atNs)
        return track
    }

    private func update(_ track: inout Track, _ sample: FaceSample, _ atNs: Int64) {
        let fresh = track.measuredNs == nil
        let dt = track.measuredNs.map { Float(atNs - $0) / 1e9 } ?? 0
        if dt > Self.maxGapSec {
            track.rigid.reset()
            track.shape.reset()
        }
        track.measuredNs = atNs
        track.raw = sample.points
        let pose = HeadPose(fitting: sample.points, to: mesh)
        let size = pose.scale * Self.faceWidthCm
        var roll = pose.rollDeg * .pi / 180
        roll += ((track.turns - roll) / Self.turn).rounded() * Self.turn
        track.turns = roll
        // 動きを顔の大きさで割って、近くても遠くても同じ効き方にする。
        track.rigid.next([SIMD4(pose.shift.x / track.unit, pose.shift.y / track.unit, log(size), roll)], dtSec: dt)
        let (c, s) = (cos(roll) / size, sin(roll) / size)
        track.shape.next(sample.points.map { p in
            let q = p - pose.shift
            return SIMD3(q.x * c + q.y * s, -q.x * s + q.y * c, q.z / size)
        }, dtSec: dt)
        track.corrected = true
        note(sample.colors, &track, dt, fresh)
    }

    private func note(_ colors: FaceColors, _ track: inout Track, _ dt: Float, _ fresh: Bool) {
        let slow = fresh ? 1 : 1 - exp(-dt / Self.colorSec)
        // 肌と比べた唇の色が、ふだんから急に変わったら、手やマイクで隠れている。
        let now = Self.lipTone(colors)
        track.lipTarget = (1 - smoothStep(0.045, 0.085, length(now - track.lipBase))) * smoothStep(0.03, 0.10, colors.mouthLine)
        track.lipBase += slow * track.lipTarget * (now - track.lipBase)
        track.view.skin += slow * (colors.skin - track.view.skin)
        track.view.lip += (fresh ? 1 : slow * track.lipTarget) * (colors.lip - track.view.lip)
        track.view.eyesVisible += (fresh ? 1 : 1 - exp(-dt / 0.2)) * (Self.visible(colors) - track.view.eyesVisible)
    }

    private static func visible(_ colors: FaceColors) -> SIMD2<Float> {
        SIMD2(smoothStep(0.35, 0.75, colors.eyesSeen.x), smoothStep(0.35, 0.75, colors.eyesSeen.y))
    }

    /// 肌と比べた唇の色み（赤と青の割合の差）。
    private static func lipTone(_ colors: FaceColors) -> SIMD2<Float> {
        func ratio(_ c: SIMD3<Float>) -> SIMD2<Float> { SIMD2(c.x, c.z) / max(0.05, c.sum()) }
        return ratio(colors.lip) - ratio(colors.skin)
    }

    /// `atNs` のコマに描く顔。大きい顔から順。
    mutating func frame(_ atNs: Int64) -> [FaceView] {
        for i in tracks.indices { advance(&tracks[i], atNs) }
        tracks.removeAll { $0.isStale(atNs) && $0.view.strength == 0 }
        return tracks.map(\.view).enumerated().sorted { ($1.element.size, $0.offset) < ($0.element.size, $1.offset) }.map(\.element)
    }

    private func advance(_ track: inout Track, _ atNs: Int64) {
        let passed = track.shownNs.map { (Float(atNs - $0) / 1e9).held(0, 0.2) } ?? 0
        track.shownNs = atNs
        let stale = track.isStale(atNs)
        let change = stale ? -passed / Self.fadeOutSec : passed / Self.fadeInSec
        track.view.strength = (track.view.strength + change).held(0, 1)
        if stale, track.view.strength == 0 { return }
        track.view.lipVisible += (1 - exp(-passed / 0.08)) * (track.lipTarget - track.view.lipVisible)
        // 止まる・向きを変えるときに行き過ぎないよう、先へ延ばすのは短い時間だけ。
        let ahead = max(min(track.age(atNs), Self.maxAheadSec), 0)
        let (value, speed) = (track.rigid.value[0], track.rigid.speed[0])
        let begins = track.view.strength == 0 || passed == 0
        // 新しい検出のたびに位置が跳ばないよう、食い違いは数コマに分けて詰める。
        for i in 0..<4 {
            // 揺れを速さと取り違えて延ばさない。ゆっくりのうちは延ばさず、はっきり動いたら延ばす。
            let to = value[i] + speed[i] * ahead * smoothStep(0.02, 0.15, abs(speed[i]))
            if track.corrected { track.jump[i] = begins ? 0 : track.shown[i] + speed[i] * passed - to }
            track.jump[i] *= exp(-passed / Self.catchUpSec)
            track.shown[i] = to + track.jump[i]
        }
        track.corrected = false
        track.view.center = SIMD2(track.shown.x, track.shown.y) * track.unit
        track.view.size = exp(track.shown.z)
        track.view.roll = track.shown.w
        let blend = begins ? 1 : 1 - exp(-passed / Self.shapeFollowSec)
        for i in track.view.points.indices { track.view.points[i] += blend * (track.shape.value[i] - track.view.points[i]) }
        track.view.pose = HeadPose(fitting: track.view.points, to: mesh)
    }

    /// 標準の顔の幅。
    static let faceWidthCm: Float = 15.4
    private static let minPresence: Float = 0.5
    private static let maxMisfitCm: Float = 2.2
    private static let rigidCutoffHz: Float = 1.5
    private static let rigidBeta: Float = 90
    private static let shapeCutoffHz: Float = 1.6
    private static let shapeBeta: Float = 40
    private static let maxGapSec: Float = 0.35
    private static let maxAheadSec: Float = 0.12
    private static let fadeInSec: Float = 0.25
    private static let fadeOutSec: Float = 0.25
    private static let catchUpSec: Float = 0.03
    private static let colorSec: Float = 0.8
    private static let shapeFollowSec: Float = 0.03
    private static let turn: Float = 2 * .pi
}
