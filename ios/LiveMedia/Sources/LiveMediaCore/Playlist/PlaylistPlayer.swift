import Foundation
import LiveCore

public enum MediaKind: Sendable { case video, sound, still }

/// 端末内のファイルの復号。試験で差し替える。
public protocol MediaReader: Sendable {
    /// 読めなければ nil。
    func kind(of file: URL) -> MediaKind?

    /// `fromMs` から終わりまで、元の速さで流す。終わるまで戻らない。`stop` が true を返したら途中でやめる。
    /// 音は 48kHz・左右交互で `ring` に書く（一杯なら待たされる）。
    /// - Returns: やめたとき・OS が復号を止めたときの位置（ミリ秒）。最後まで流したら nil。
    func play(
        _ file: URL, kind: MediaKind, fromMs: Int64, ring: PcmRing, onFrame: (any MediaImage, SourceShape) -> Void, stop: () -> Bool
    ) throws -> Int64?

    /// 短い音を全部読む。48kHz・左右交互。`maxFrames` で切る。
    func load(_ file: URL, maxFrames: Int) throws -> [Float]
}

/// 頼んでいないのに OS が復号を止めたとき、続きを試すまで待つ長さ（秒）。
let mediaRetrySec = 0.3

/// 動画・画像・曲を順に流す（F-22）。場面の `Layer.Playlist` が見えているあいだだけある。
///
/// - 流しているものは、いつも1つだけ
/// - 読めないものは飛ばす。1周して何も流れなければ、空回りしないようにやめる
/// - `paused` のあいだは復号器ごと放し、最後の1枚のまま止める。戻したら続きから流す
///
/// 画像はここでは描かず、`now` で知らせる（文字や画像と同じ道で1度だけ絵にするため）。
final class PlaylistPlayer: PcmSource, @unchecked Sendable {
    /// いま画面に出すもの。
    enum Now {
        /// 始まる前・曲のあいだ・流し終えたあと。
        case nothing
        case video(any MediaImage, SourceShape)
        case still(assetId: String)
    }

    let assetIds: [String]
    let stillMs: Int64
    private let assets: any AssetResolver
    private let media: any MediaReader
    private let ring = PcmRing(capacityFrames: AudioSpec.sampleRate / 4)
    /// 音のスレッドだけで触る。出だしが急に大きくならないよう、0 から上げる。
    private var gain = SmoothGain(0)

    private let condition = NSCondition()
    // ここから下は `condition` を取っているあいだだけ触る。
    private var nowStorage = Now.nothing
    private var pausedStorage = false
    private var loopStorage: Bool
    private var volumeStorage: Float
    private var closed = false

    init(assets: any AssetResolver, media: any MediaReader, assetIds: [String], stillMs: Int64, loop: Bool, volume: Float, paused: Bool) {
        self.assets = assets
        self.media = media
        self.assetIds = assetIds
        self.stillMs = stillMs
        loopStorage = loop
        volumeStorage = volume
        pausedStorage = paused
        let thread = Thread { [self] in run() }
        thread.name = "playlist"
        thread.start()
    }

    var now: Now { condition.withLock { nowStorage } }

    /// 流し終えた・閉じた。
    var isClosed: Bool { condition.withLock { closed } }

    func update(loop: Bool, volume: Float, paused: Bool) {
        condition.withLock {
            loopStorage = loop
            volumeStorage = volume
            pausedStorage = paused
            condition.broadcast()
        }
    }

    func close() {
        condition.withLock {
            closed = true
            condition.broadcast()
        }
        ring.close()
    }

    func read(into out: inout [Float]) {
        guard ring.pull(into: &out) > 0 else { return }
        let target = condition.withLock { volumeStorage }
        for i in 0..<out.count / 2 {
            let g = gain.next(target)
            out[i * 2] *= g
            out[i * 2 + 1] *= g
        }
    }

    // MARK: - 再生のスレッド

    private func run() {
        var failures = 0
        var index = 0
        while !isClosed, failures < assetIds.count {
            failures = play(assetIds[index]) ? 0 : failures + 1
            index += 1
            if index == assetIds.count {
                if !condition.withLock({ loopStorage }) { break }
                index = 0
            }
        }
        condition.withLock {
            closed = true
            nowStorage = .nothing
        }
    }

    private func show(_ next: Now) { condition.withLock { nowStorage = next } }

    /// 流せたか。
    private func play(_ assetId: String) -> Bool {
        guard let file = assets.resolve(assetId), let kind = media.kind(of: file) else { return false }
        if kind == .still {
            show(.still(assetId: assetId))
            waitStill()
            return true
        }
        // 動画は、最初の絵が出るまで前の絵を残す。先に切り替えると、一瞬だけ黒くなる。
        if kind == .sound { show(.nothing) }
        var position: Int64? = 0
        do {
            while let from = position {
                guard waitWhilePaused() else { return true }
                position = try media.play(
                    file, kind: kind, fromMs: from, ring: ring,
                    onFrame: { self.show(.video($0, $1)) },
                    stop: { self.condition.withLock { self.closed || self.pausedStorage } }
                )
                if position != nil { waitBeforeRetry() }
            }
        } catch {
            return false
        }
        return true
    }

    /// 止まっているあいだの長さは数えない。
    private func waitStill() {
        condition.lock()
        defer { condition.unlock() }
        var left = Double(stillMs) / 1_000
        while left > 0, !closed {
            if pausedStorage {
                condition.wait()
                continue
            }
            let from = Date()
            _ = condition.wait(until: from.addingTimeInterval(left))
            left -= Date().timeIntervalSince(from)
        }
    }

    /// 裏に回ったときは、`paused` が立つより先に OS が復号を止めることがある。空回りしないように少し待つ。
    private func waitBeforeRetry() {
        condition.lock()
        defer { condition.unlock() }
        if !closed, !pausedStorage { _ = condition.wait(until: Date().addingTimeInterval(mediaRetrySec)) }
    }

    /// 続けてよければ true。閉じられていれば false。
    private func waitWhilePaused() -> Bool {
        condition.lock()
        defer { condition.unlock() }
        while pausedStorage, !closed { condition.wait() }
        return !closed
    }
}

/// 再生リストの、映像の側。場面に出ているあいだだけ `PlaylistPlayer` を持ち、出ていなければ復号器もスレッドも無い。
/// `queue` の上だけで使う。
final class PlaylistStage {
    enum Shown {
        case nothing
        case still(assetId: String)
        case video(SceneComposer.Source)
    }

    private let assets: any AssetResolver
    private let media: any MediaReader
    /// 流していなければ nil。
    private let onAudio: ((any PcmSource)?) -> Void
    private var player: PlaylistPlayer?

    init(assets: any AssetResolver, media: any MediaReader, onAudio: @escaping ((any PcmSource)?) -> Void) {
        self.assets = assets
        self.media = media
        self.onAudio = onAudio
    }

    func sync(_ scene: Scene, paused: Bool) {
        var layer: Layer.Playlist?
        for case .playlist(let l) in scene.layers where l.visible && l.opacity > 0 && !l.assetIds.isEmpty {
            layer = l
            break
        }
        if let player, let layer, player.assetIds == layer.assetIds, player.stillMs == layer.stillMs {
            player.update(loop: layer.loop, volume: layer.volume, paused: paused)
            return
        }
        close()
        guard let layer else { return }
        let next = PlaylistPlayer(
            assets: assets, media: media, assetIds: layer.assetIds, stillMs: layer.stillMs, loop: layer.loop, volume: layer.volume, paused: paused
        )
        player = next
        onAudio(next)
    }

    var shown: Shown {
        switch player?.now ?? .nothing {
        case .nothing: .nothing
        case .still(let assetId): .still(assetId: assetId)
        case .video(let image, let shape): .video(.init(image: image, shape: shape))
        }
    }

    func close() {
        guard let old = player else { return }
        player = nil
        onAudio(nil)
        old.close()
    }
}
