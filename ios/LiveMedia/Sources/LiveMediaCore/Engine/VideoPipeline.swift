import Foundation
import LiveCore
import Synchronization

/// 映像のうち、利用者と自動制御が変えられるもの。いつも最後の値だけを使う。
struct VideoSettings {
    var scene = Scene(id: "", name: "")
    var overlay = OverlayContent()
    var effects = EffectSettings()
    /// 手元の映りの左から、直す前の絵を見せる幅（0〜1）。
    var original: Float = 0
    var controls = CameraControls()
    var quality: QualityState
    var standby = StandbyPicture.standard
    var pictures: [String: LayerPicture] = [:]
    var feeds: [FeedSource: any VideoFeed] = [:]
}

/// 映像の道が要る部品。
struct VideoParts {
    var cameras: any CameraDriver
    var renderer: any VideoRenderer
    var encoders: any VideoEncoderFactory
    var painter: any ArtworkPainter
    var media: any MediaReader
    var assets: any AssetResolver
    /// 映像の仕事の列。`VideoPipeline` の全部が、この上で動く。
    var queue: any WorkQueue
    /// 字と画像を絵に起こす列。
    var worker: any WorkQueue
    /// 無ければ、顔の補正だけを出さない。
    var faces: FaceParts?
    var epochMs: @Sendable () -> Int64
}

/// カメラの絵 → 合成 → 符号化器とプレビュー。`parts.queue` の上で全部を行う。
///
/// 描くきっかけはカメラのコマ。カメラが止まっている（切り替え中・取り上げられた・場面に無い）あいだは、
/// 同じ間隔のタイマーで最後の画を描き続け、配信の映像を途切れさせない。
/// 裏に回ったら描くのをやめ、先に作っておいた待機の画（`StandbyLoop`）に替える。
final class VideoPipeline: @unchecked Sendable {
    enum Event: Sendable {
        case problem(place: String, EngineFailure?)
        /// 続けられない。以後は何も描かない。
        case fatal(EngineFailure)
        case alertSound(URL, volume: Float)
        /// 動画と曲の貼り付けの音。流していなければ nil。
        case playlistAudio((any PcmSource)?)
        case cameraPressure(ThermalStatus?)
        /// 熱でもう1台のカメラを閉じた・戻した。
        case heldInset(HeldInset?)
        /// 端末の画面を撮る拡張（F-20）に頼む形。いまの配信で1度も場面に出していなければ nil。
        case screen(ScreenShape?)
    }

    /// 符号化しているあいだだけある。
    private struct Session {
        var gate: PtsGate
        /// 1コマでも出てきたか。出たあとは、符号化の方式を変えない（受け手が受け取れない）。
        var produced = false
    }

    private final class OpenEncoder {
        let id: Int
        let spec: VideoSpec
        let encoding: any VideoEncoding
        let output: Output

        init(_ id: Int, _ spec: VideoSpec, _ encoding: any VideoEncoding, _ output: Output) {
            self.id = id
            self.spec = spec
            self.encoding = encoding
            self.output = output
        }
    }

    private struct OpenFeed {
        let feed: any VideoFeed
        var source: SceneComposer.Source?
        /// 切れている。止まった絵を出し続けないよう、つながるまで描かない。
        var lost = false
    }

    private struct Counts {
        var captured: Int64 = 0
        var encoded: Int64 = 0
        var dropped: Int64 = 0
        var compose = RollingPercentile()
    }

    private static let encoderPlace = "video-encoder"
    private static let rendererPlace = "renderer"
    private static let backgroundPlace = "background"
    private static let msNs: Int64 = 1_000_000
    static let firstImageWaitNs = 5_000 * msNs
    /// ふつうは1秒以内に出てくる。
    static let firstFrameWaitNs = 3_000 * msNs
    /// 暗い所での長い露出や、開き直しの途中と取り違えない長さ。
    private static let cameraStallMs: Int64 = 5_000
    private static let encoderStallMs: Int64 = 8_000
    private static let reducedPreviewFps = 10
    private static let maxEncoderFailures = 5
    private static let maxRenderFailures = 10
    private static let basicFps = 30
    /// 描いている途中のコマの上限。GPU が遅れたら、積まずに捨てる（遅れが積もると、口と声がずれる）。
    private static let maxInFlight = 2
    /// 待機の画の作り直しをまとめる長さ。
    private static let standbyDelayNs = 1_000 * msNs

    private let parts: VideoParts
    private let config: EngineConfig
    private let hub: SinkHub
    private let onEvent: @Sendable (Event) -> Void
    private let design: DesignCanvas
    private let counts = Mutex(Counts())

    // ここから下は `queue` の上だけで触る。
    private var settings: VideoSettings
    private let composer: SceneComposer
    private let artworks: ArtworkStore
    private let standbyArtworks: ArtworkStore
    private let playlist: PlaylistStage
    /// 頼まれた画質の符号化器が使えないと分かった。準備し直すまで、ふつうの画質で続ける。
    private var reduced = false
    private var failed = false
    private var background = false

    private var plan = CameraPlan()
    private var sources: [CameraFacing: SceneComposer.Source] = [:]
    /// 主の画面に出している絵。切り替え中は、次が届くまで前のものを出し続ける。
    private var shown: (facing: CameraFacing, source: SceneComposer.Source)?
    /// 小窓の最後のコマ。熱でもう1台のカメラを閉じているあいだ、写真として出す。
    private var still: (facing: CameraFacing, source: SceneComposer.Source)?
    private var heldInset: HeldInset?
    private var feeds: [FeedSource: OpenFeed] = [:]
    private var pictures: [String: (picture: LayerPicture, image: any MediaImage)] = [:]
    private var focused: (point: FocusPoint, at: FocusPoint)?
    private var pacer: FramePacer
    private var latencyNs: Int64 = 0
    private var cameraStall = StallDetector(limitMs: cameraStallMs)
    private var readyWaiters: [@Sendable (EngineFailure?) -> Void] = []
    private var ready: (done: Bool, failure: EngineFailure?) = (false, nil)

    private var session: Session?
    private var encoder: OpenEncoder?
    /// 前の符号化器の知らせを、いまのものと取り違えないための番号。
    private var encoderId = 0
    private var encoderFailures = 0
    private var encoderStall = StallDetector(limitMs: encoderStallMs)
    private var renderFailures = 0
    private var inFlight = 0

    /// 裏で、符号化されたまま流している画面の映像。
    private var relay: (any VideoFeed)?
    private var relaying = false
    private var screen: ScreenShape?

    private var standby: StandbyLoop?
    private var standbyWanted = false

    private weak var preview: (any PreviewOutput)?
    private var previewCleared = false
    private var previewLimiter = RateLimiter()
    private var drawingOriginal = false

    private var holdTimer: WorkTicket?
    private var reopenTimer: WorkTicket?
    private var firstFrameTimer: WorkTicket?
    private var standbyTimer: WorkTicket?

    init(
        parts: VideoParts, config: EngineConfig, settings: VideoSettings, hub: SinkHub, onEvent: @escaping @Sendable (Event) -> Void
    ) {
        self.parts = parts
        self.config = config
        self.settings = settings
        self.hub = hub
        self.onEvent = onEvent
        design = DesignCanvas(config.orientation)
        pacer = FramePacer(fps: settings.quality.fps)
        artworks = ArtworkStore(painter: parts.painter, renderer: parts.renderer, queue: parts.queue, worker: parts.worker)
        standbyArtworks = ArtworkStore(painter: parts.painter, renderer: parts.renderer, queue: parts.queue, worker: parts.worker)
        composer = SceneComposer(
            design, artworks, AnimationStore(painter: parts.painter, renderer: parts.renderer, queue: parts.queue, worker: parts.worker),
            parts.faces.map { FaceDesk($0, renderer: parts.renderer, queue: parts.queue) }
        )
        playlist = PlaylistStage(assets: parts.assets, media: parts.media) { onEvent(.playlistAudio($0)) }
        parts.queue.post { self.setUp() }
    }

    // MARK: - 外から呼ぶ口（どのスレッドからでも）

    /// 最初の画が届くか、開けない理由が分かるまで待つ。届かないだけなら、待つのをやめて進む。
    func awaitReady() async -> EngineFailure? {
        await withCheckedContinuation { done in
            parts.queue.post { [self] in
                if ready.done { done.resume(returning: ready.failure) } else { readyWaiters.append { done.resume(returning: $0) } }
            }
        }
    }

    func update(_ change: @escaping @Sendable (inout VideoSettings) -> Void) {
        parts.queue.post { [self] in
            var next = settings
            change(&next)
            apply(next)
        }
    }

    /// 符号化を始める。開けなければ、自分でやり直し続ける。裏にいるなら、戻ったときに始まる。
    func startEncoding(startNs: Int64) async {
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
            parts.queue.post { [self] in
                defer { done.resume() }
                guard !failed else { return }
                session = Session(gate: PtsGate(startNs: startNs))
                encoderFailures = 0
                if background { onEvent(.problem(place: Self.backgroundPlace, .background)) }
                openEncoder()
                syncScreen()
                wantStandby()
                hold(afterNs: 0)
            }
        }
    }

    /// 残りを出し終えてから返る。
    func stopEncoding() async {
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
            parts.queue.post { [self] in
                session = nil
                reopenTimer?.cancel()
                firstFrameTimer?.cancel()
                standbyTimer?.cancel()
                closeEncoder()
                syncScreen()
                standby = nil
                done.resume()
            }
        }
    }

    func requestKeyFrame() { parts.queue.post { [self] in encoder?.output.askForKey() } }

    func attach(_ surface: any PreviewOutput) {
        parts.queue.post { [self] in
            preview = surface
            previewCleared = false
            hold(afterNs: 0)
        }
    }

    func detach(_ surface: any PreviewSurface) {
        parts.queue.post { [self] in if preview === surface { preview = nil } }
    }

    /// 裏に回った・表に戻った。
    func setBackground(_ on: Bool) {
        parts.queue.post { [self] in
            guard on != background, !failed else { return }
            background = on
            onEvent(.problem(place: Self.backgroundPlace, on && session != nil ? .background : nil))
            if on { leave() } else { comeBack() }
        }
    }

    func close() async {
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
            parts.queue.post { [self] in
                tearDown()
                done.resume()
            }
        }
        await parts.cameras.close()
    }

    /// 1秒ごとの集計のための数。`start` からの累計。
    func takeCounts() -> (captured: Int64, encoded: Int64, dropped: Int64, composeMsP95: Float?) {
        counts.withLock { ($0.captured, $0.encoded, $0.dropped, $0.compose.p95) }
    }

    func resetCounts() { counts.withLock { $0 = Counts() } }

    // MARK: - 準備と片づけ

    private var nowMs: Int64 { parts.queue.nowNs / Self.msNs }

    private func setUp() {
        parts.cameras.open(config.orientation) { [weak self, queue = parts.queue] event in
            queue.post { [weak self] in self?.onCamera(event) }
        }
        syncInputs()
        noteOverlay()
        syncPictures()
        if plan.main == nil { finishReady(nil) }
        parts.queue.post(afterNs: Self.firstImageWaitNs) { [weak self] in self?.finishReady(nil) }
        hold(afterNs: pacer.intervalNs)
    }

    private func finishReady(_ failure: EngineFailure?) {
        guard !ready.done else { return }
        ready = (true, failure)
        for waiter in readyWaiters { waiter(failure) }
        readyWaiters.removeAll()
    }

    private func tearDown() {
        failed = true
        session = nil
        for timer in [holdTimer, reopenTimer, firstFrameTimer, standbyTimer] { timer?.cancel() }
        closeEncoder()
        syncScreen()
        for open in feeds.values { open.feed.close() }
        feeds.removeAll()
        playlist.close()
        sources.removeAll()
        shown = nil
        pictures.removeAll()
        preview = nil
        finishReady(.camera)
    }

    private func fatal(_ failure: EngineFailure) {
        guard !failed else { return }
        failed = true
        for timer in [holdTimer, reopenTimer, firstFrameTimer, standbyTimer] { timer?.cancel() }
        closeEncoder()
        finishReady(failure)
        onEvent(.fatal(failure))
    }

    // MARK: - 設定

    private func apply(_ next: VideoSettings) {
        guard !failed else { return }
        let before = settings
        settings = next
        pacer.fps = quality.fps
        syncInputs()
        syncPictures()
        noteOverlay()
        if let encoder {
            let size = spec
            if size.width != encoder.spec.width || size.height != encoder.spec.height {
                // 大きさは途中で変えられない。残りを出し終えてから替える（順番を守るため）。
                closeEncoder()
                if !background { openEncoder() }
            } else if next.quality.videoBitrateKbps != before.quality.videoBitrateKbps {
                encoder.encoding.setBitrate(kbps: next.quality.videoBitrateKbps)
            }
        }
        if next.standby != before.standby || next.quality.resolution != before.quality.resolution { wantStandby() }
        if next.quality.preview != .off { previewCleared = false }
        if holdTimer == nil { hold(afterNs: pacer.intervalNs) }
    }

    /// いま使う画質。
    private var quality: QualityState {
        var quality = settings.quality
        if reduced {
            quality.resolution = min(quality.resolution, .p1080)
            quality.fps = min(quality.fps, Self.basicFps)
        }
        return quality
    }

    private var spec: VideoSpec {
        let (width, height) = Geometry.canvas(quality.resolution, config.orientation)
        return VideoSpec(
            width: width, height: height, fps: quality.fps, bitrateKbps: quality.videoBitrateKbps, keyFrameIntervalSec: config.keyFrameIntervalSec,
            codec: reduced || !parts.encoders.supportsHevc ? .h264 : config.codec
        )
    }

    private func allows(_ load: OptionalLoad) -> Bool { settings.quality.thermalLevel.allows(load) }

    private func noteOverlay() {
        guard let layer = composer.note(settings.overlay, scene: settings.scene, allowsMotion: allows(.motion), nowMs: nowMs),
              let sound = layer.soundAssetId.flatMap(parts.assets.resolve) else { return }
        onEvent(.alertSound(sound, volume: layer.soundVolume))
    }

    /// 画面の側が描いた絵。場面から消えたものは捨て、替わったものだけを GPU に送る。
    private func syncPictures() {
        let wanted = settings.pictures
        pictures = pictures.filter { wanted[$0.key] == $0.value.picture }
        for (id, picture) in wanted where pictures[id] == nil {
            if let image = parts.renderer.makeImage(PaintedPicture(picture)) { pictures[id] = (picture, image) }
        }
    }

    private func syncInputs() {
        let before = plan
        plan = CameraPlan(
            settings.scene, available: Set(parts.cameras.cameras.map(\.facing)), together: parts.cameras.frontAndBackTogether, off: settings.controls.off
        )
        let wantedPip = plan.pip
        if let pip = wantedPip, !allows(.secondCamera) {
            if let last = sources[pip] { still = (pip, last) }
            plan.pip = nil
        }
        // 小窓を外した・前後を入れ替えたら、古い写真は使わない。
        if still?.facing != wantedPip { still = nil }
        let held: HeldInset? = wantedPip == nil || plan.pip != nil ? nil : still == nil ? .missing : .photo
        if held != heldInset {
            heldInset = held
            onEvent(.heldInset(held))
        }
        for facing in before.open.subtracting(plan.open) {
            sources[facing] = nil
            onEvent(.problem(place: Self.place(facing), nil))
        }
        if let main = plan.main {
            if let source = sources[main] { shown = (main, source) }
        } else {
            shown = nil
        }
        parts.cameras.apply(CameraRequest(
            plan: plan, shortSide: quality.resolution.shortSide, fps: quality.fps, controls: settings.controls, focusAt: focusAt()
        ))
        syncFeeds()
        syncScreen()
        playlist.sync(settings.scene, paused: !allows(.playlist) || background)
    }

    /// 触った1点が、カメラの絵のどこか。絵が動いても、頼まれたときの場所のままにする。まだ絵が無ければ nil。
    private func focusAt() -> FocusPoint? {
        guard let point = settings.controls.focus else {
            focused = nil
            return nil
        }
        if let focused, focused.point == point { return focused.at }
        guard let shown, shown.facing == plan.main else { return nil }
        for case .camera(let layer) in settings.scene.layers {
            var shape = shown.source.shape
            shape.mirrored = shape.mirrored != layer.mirrored
            let at = Geometry.sourcePoint(shape, frame: layer.frame, canvasW: design.width, canvasH: design.height, x: point.x, y: point.y)
            focused = (point, FocusPoint(x: at.x, y: at.y))
            return focused?.at
        }
        return nil
    }

    /// 場面に出ている外の映像だけを開く。出していないあいだの復号の熱を 0 にするため。
    private func syncFeeds() {
        var wanted: [FeedSource: any VideoFeed] = [:]
        for case .feed(let layer) in settings.scene.layers where layer.visible && layer.opacity > 0 && !background {
            if let feed = settings.feeds[layer.source] { wanted[layer.source] = feed }
        }
        for (source, open) in feeds where wanted[source] !== open.feed {
            feeds[source] = nil
            open.feed.close()
            onEvent(.problem(place: Self.place(source), nil))
        }
        for (source, feed) in wanted where feeds[source] == nil {
            feeds[source] = OpenFeed(feed: feed)
            feed.open { [weak self, queue = parts.queue] event in
                queue.post { [weak self] in self?.onFeed(source, feed, event) }
            }
        }
    }

    /// 端末の画面（F-20）。拡張に頼む形を伝え、裏にいるあいだは、拡張が作った映像をそのまま配信に流す。
    private func syncScreen() {
        let shown = settings.scene.shows(.screen)
        let spec = spec
        // 1度出したら、配信が終わるまで受け口を残す。場面を替えるたびに、撮り直しの許可を求めないため。
        let next = session != nil && (shown || screen != nil) ? ScreenShape(
            width: spec.width, height: spec.height, fps: spec.fps, bitrateKbps: spec.bitrateKbps, codec: spec.codec, isShown: shown
        ) : nil
        if next != screen {
            screen = next
            onEvent(.screen(next))
        }
        let wanted = background && shown && session != nil ? settings.feeds[.screen] : nil
        guard relay !== wanted else { return }
        relay?.close()
        relay = wanted
        stopRelaying()
        wanted?.relay { [weak self, queue = parts.queue] event in queue.post { [weak self] in self?.onRelay(wanted, event) } }
    }

    private func onRelay(_ feed: (any VideoFeed)?, _ event: RelayEvent) {
        guard relay === feed, session != nil else { return }
        guard case .frame(let frame, let format, let atNs) = event else { return stopRelaying() }
        // 方式が違うと、受け手が受け取れない。頼み直した形で届くまで待つ。
        guard relaying || frame.isKeyFrame, format.codec == spec.codec, let ptsUs = session?.gate.place(atNs),
              let placed = try? EncodedFrame(kind: .video, data: frame.data, ptsUs: ptsUs, isKeyFrame: frame.isKeyFrame) else { return }
        if !relaying {
            relaying = true
            onEvent(.problem(place: Self.backgroundPlace, nil))
        }
        hub.onVideoFormat(format)
        hub.onFrame(placed)
        counts.withLock { $0.encoded += 1 }
    }

    /// 画面の映像が途切れた。待機の画に戻す。
    private func stopRelaying() {
        guard relaying else { return }
        relaying = false
        guard background, session != nil else { return }
        onEvent(.problem(place: Self.backgroundPlace, .background))
        showStandby()
    }

    private func onFeed(_ source: FeedSource, _ feed: any VideoFeed, _ event: FeedEvent) {
        guard feeds[source]?.feed === feed else { return }
        switch event {
        // 描くきっかけは、いつもカメラのコマかタイマー。届いた絵は、次に描くときに使う。
        case .frame(let image, let shape): feeds[source]?.source = .init(image: image, shape: shape)
        case .lost(let lost):
            feeds[source]?.lost = lost
            if lost { feeds[source]?.source = nil }
            onEvent(.problem(place: Self.place(source), lost ? .feed : nil))
        }
    }

    private static func place(_ facing: CameraFacing) -> String { "camera-\(facing.rawValue)" }

    private static func place(_ source: FeedSource) -> String { "feed-\(source.rawValue)" }

    // MARK: - カメラ

    private func onCamera(_ event: CameraEvent) {
        guard !failed else { return }
        switch event {
        case .frame(let facing, let image, let shape, let atNs):
            guard plan.open.contains(facing), !background else { return }
            let source = SceneComposer.Source(image: image, shape: shape)
            sources[facing] = source
            if facing == plan.pip { still = nil }
            guard facing == plan.main else { return }
            let first = shown == nil || shown?.facing != facing
            shown = (facing, source)
            counts.withLock { $0.captured += 1 }
            latencyNs = min(max(parts.queue.nowNs - atNs, 0), 200 * Self.msNs)
            finishReady(nil)
            // 触った場所は、絵が届いて初めてどこか分かる。
            if first, settings.controls.focus != nil, focused == nil { syncInputs() }
            if isWatched, pacer.accept(atNs) { render(atNs) }
        case .dropped(let facing):
            if facing == plan.main { counts.withLock { $0.dropped += 1 } }
        case .problem(let facing, let failure):
            guard plan.open.contains(facing) else { return }
            onEvent(.problem(place: Self.place(facing), failure))
            // 使われているだけなら、空いたら自分で開くので、準備は済んだものとして進める。
            if let failure, facing == plan.main { finishReady(failure == .cameraBusy ? nil : failure) }
        case .pressure(let status): onEvent(.cameraPressure(status))
        }
    }

    /// 失敗の知らせも無いまま絵が来なくなることがある。待っていても戻らないので、開き直す。
    private func reviveCamera() {
        guard plan.main != nil else { return cameraStall.reset() }
        guard cameraStall.isStalled(counts.withLock { $0.captured }, nowMs: nowMs) else { return }
        cameraStall.reset()
        parts.cameras.restart()
    }

    // MARK: - 描く

    private var isWatched: Bool { session != nil || preview != nil }

    /// カメラのコマが来なければ、`afterNs` 後に最後の画を描く。
    private func hold(afterNs: Int64) {
        holdTimer?.cancel()
        guard !failed, isWatched else {
            holdTimer = nil
            return
        }
        holdTimer = parts.queue.post(afterNs: afterNs) { [weak self] in self?.renderHeld() }
    }

    private func renderHeld() {
        guard isWatched, !failed else { return holdTimer = nil }
        if background { return sendStandby() }
        reviveCamera()
        render(parts.queue.nowNs - latencyNs, held: true)
    }

    private func render(_ atNs: Int64, held: Bool = false) {
        hold(afterNs: held || plan.main == nil ? pacer.intervalNs : pacer.intervalNs * 5 / 2)
        reviveEncoder()
        guard inFlight < Self.maxInFlight else { return countDrop() }
        // 符号化器の作り直しの途中なら、時刻を進めずに数だけ数える。
        if encoder == nil { countDrop() }
        let ptsUs = encoder == nil ? nil : session?.gate.next(atNs)
        let screen = previewWanted()
        guard ptsUs != nil || screen != nil else { return }

        let (width, height) = (spec.width, spec.height)
        let job = composer.compose(.init(
            scene: settings.scene, overlay: settings.overlay, effects: settings.effects, pictures: pictures.mapValues(\.image),
            quality: quality, allowsMotion: allows(.motion), animatesImages: config.animatedImages, mainCamera: shown,
            // 冷めて開き直した直後は、最初のコマが届くまで写真のまま。
            pipCamera: plan.pip.flatMap { facing in sources[facing].map { (facing, $0) } } ?? still,
            standby: shown == nil ? settings.standby : nil,
            feeds: feeds.compactMapValues { $0.lost ? nil : $0.source }, playlist: playlist.shown, atNs: atNs, nowMs: nowMs, epochMs: parts.epochMs()
        ), width: width, height: height)
        inFlight += 1
        parts.renderer.render(job) { [weak self, queue = parts.queue] result in
            queue.post { [weak self] in self?.onRendered(result, job, ptsUs, screen) }
        }
    }

    private func countDrop() { if session != nil { counts.withLock { $0.dropped += 1 } } }

    private func onRendered(_ result: RenderResult, _ job: RenderJob, _ ptsUs: Int64?, _ screen: (any PreviewOutput)?) {
        inFlight -= 1
        guard !failed else { return }
        switch result {
        case .image(let image, let ms):
            if renderFailures > 0 {
                renderFailures = 0
                onEvent(.problem(place: Self.rendererPlace, nil))
            }
            counts.withLock { $0.compose.add(ms) }
            if let ptsUs { encode(image, ptsUs) }
            if let screen, screen === preview { settings.original > 0 ? showOriginal(job, image, screen) : screen.show(image) }
        case .busy: if ptsUs != nil { countDrop() }
        case .suspended: break
        case .failed:
            if ptsUs != nil { countDrop() }
            // 裏に回る直前の描画は、OS が捨てることがある。
            guard !background else { return }
            renderFailures += 1
            onEvent(.problem(place: Self.rendererPlace, .gpu))
            if renderFailures > Self.maxRenderFailures { fatal(.gpu) }
        }
    }

    /// 直す前の絵を、手元の映りのためだけにもう1枚描く。配信に出す絵は、先に符号化へ渡してある。
    private func showOriginal(_ job: RenderJob, _ corrected: any MediaImage, _ screen: any PreviewOutput) {
        // 前の1枚が終わらないうちは描かない。見比べる絵がなめらかでなくても、配信のコマを優先する。
        guard !drawingOriginal else { return }
        drawingOriginal = true
        parts.renderer.render(job.original(settings.original, besides: corrected)) { [weak self, queue = parts.queue] result in
            queue.post { [weak self] in
                guard let self else { return }
                drawingOriginal = false
                if case .image(let image, _) = result, !failed, screen === preview, settings.original > 0 { screen.show(image) }
            }
        }
    }

    private func previewWanted() -> (any PreviewOutput)? {
        guard let preview else { return nil }
        switch settings.quality.preview {
        case .full: return preview
        case .reduced: return previewLimiter.tryAcquire(nowNs: parts.queue.nowNs, maxPerSec: Self.reducedPreviewFps) ? preview : nil
        case .off:
            // 止めた絵が残ると、固まったように見える。1度だけ黒で塗る。
            if !previewCleared { preview.clear() }
            previewCleared = true
            return nil
        }
    }

    // MARK: - 符号化器

    /// 出てきたものを受け手へ配る。符号化器のスレッドで動く。
    private final class Output: Sendable {
        private struct State {
            var keys: KeyFrameSchedule
            var wantsKey = false
            var count: Int64 = 0
        }

        private let hub: SinkHub
        private let state: Mutex<State>
        private let onEncoded: @Sendable (_ isFirst: Bool) -> Void
        private let onFailed: @Sendable () -> Void

        init(
            _ hub: SinkHub, keyFrameIntervalSec: Int, onEncoded: @escaping @Sendable (_ isFirst: Bool) -> Void, onFailed: @escaping @Sendable () -> Void
        ) {
            self.hub = hub
            self.onEncoded = onEncoded
            self.onFailed = onFailed
            state = Mutex(State(keys: KeyFrameSchedule(intervalSec: keyFrameIntervalSec)))
        }

        var count: Int64 { state.withLock { $0.count } }

        func askForKey() { state.withLock { $0.wantsKey = true } }

        /// 次のコマをキーフレームにするか。
        func takeKeyRequest(ptsUs: Int64) -> Bool {
            state.withLock { state in
                defer { state.wantsKey = false }
                return state.keys.shouldRequest(ptsUs: ptsUs) || state.wantsKey
            }
        }

        func accept(_ output: EncoderOutput) {
            switch output {
            case .format(let format): hub.onVideoFormat(format)
            case .frame(let frame):
                let first = state.withLock { state in
                    state.keys.onEncoded(ptsUs: frame.ptsUs, isKey: frame.isKeyFrame)
                    state.count += 1
                    return state.count == 1
                }
                hub.onFrame(frame)
                onEncoded(first)
            case .failed: onFailed()
            }
        }
    }

    private func openEncoder() {
        guard session != nil, encoder == nil, !background, !failed else { return }
        let wanted = spec
        encoderId += 1
        let id = encoderId
        let output = Output(
            hub, keyFrameIntervalSec: wanted.keyFrameIntervalSec,
            onEncoded: { [weak self, queue = parts.queue] first in
                self?.counts.withLock { $0.encoded += 1 }
                if first { queue.post { [weak self] in self?.onFirstFrame(id) } }
            },
            onFailed: { [weak self, queue = parts.queue] in queue.post { [weak self] in self?.onEncoderFailed(id) } }
        )
        do {
            encoder = OpenEncoder(id, wanted, try parts.encoders.open(wanted, onOutput: output.accept), output)
        } catch {
            if reduce() { return openEncoder() }
            return encoderFailed()
        }
        encoderStall.reset()
        firstFrameTimer?.cancel()
        // 開けたのに、いつまでも1コマも出てこない機種に備える。
        if canReduce {
            firstFrameTimer = parts.queue.post(afterNs: Self.firstFrameWaitNs) { [weak self] in
                if self?.canReduce == true { self?.onEncoderFailed(id) }
            }
        }
    }

    private func closeEncoder() {
        let old = encoder
        encoder = nil
        old?.encoding.finish()
    }

    private func encode(_ image: any MediaImage, _ ptsUs: Int64) {
        // 描いているあいだに大きさが変わった・裏に回った。
        guard let encoder, encoder.spec.width == image.width, encoder.spec.height == image.height else { return countDrop() }
        do {
            try encoder.encoding.encode(image, ptsUs: ptsUs, forceKey: encoder.output.takeKeyRequest(ptsUs: ptsUs))
        } catch {
            onEncoderFailed(encoder.id)
        }
    }

    private func onFirstFrame(_ id: Int) {
        guard encoder?.id == id else { return }
        session?.produced = true
        firstFrameTimer?.cancel()
        encoderFailures = 0
        onEvent(.problem(place: Self.encoderPlace, nil))
    }

    /// まだ1コマも出していなければ、ふつうの画質に下げて始め直せる（F-27）。
    private var canReduce: Bool {
        guard !reduced, let session, !session.produced else { return false }
        return spec.codec != .h264 || quality.resolution > .p1080 || quality.fps > Self.basicFps
    }

    private func reduce() -> Bool {
        guard canReduce else { return false }
        reduced = true
        pacer.fps = quality.fps
        syncInputs()
        return true
    }

    private func onEncoderFailed(_ id: Int) {
        guard encoder?.id == id, !background else { return }
        closeEncoder()
        if reduce() { openEncoder() } else { encoderFailed() }
    }

    private func encoderFailed() {
        encoderFailures += 1
        if encoderFailures > Self.maxEncoderFailures { return fatal(.encoder) }
        onEvent(.problem(place: Self.encoderPlace, .encoder))
        reopenTimer?.cancel()
        reopenTimer = parts.queue.post(afterNs: Int64(encoderFailures) * 200 * Self.msNs) { [weak self] in self?.openEncoder() }
    }

    /// 渡しているのに、失敗の知らせも無いまま出てこなくなった。
    private func reviveEncoder() {
        guard let encoder else { return }
        if encoderStall.isStalled(encoder.output.count, nowMs: nowMs) { onEncoderFailed(encoder.id) }
    }

    // MARK: - 裏と表

    private func leave() {
        closeEncoder()
        firstFrameTimer?.cancel()
        reopenTimer?.cancel()
        // 戻ったときに、裏に回る前の古い絵を一瞬でも出さない。
        sources.removeAll()
        shown = nil
        // 外の映像の復号も、裏では動かない。
        syncInputs()
        if session != nil { showStandby() }
    }

    private func showStandby() {
        if let standby { hub.onVideoFormat(standby.format) }
        standby?.rewind()
        hold(afterNs: 0)
    }

    private func sendStandby() {
        // 画面の映像が流れているあいだは要らない。途切れたら、また始める。
        if relaying { return holdTimer = nil }
        hold(afterNs: Int64(1_000_000_000) / Int64(max(1, standby?.format.fps ?? Self.basicFps)))
        guard standby != nil, let ptsUs = session?.gate.next(parts.queue.nowNs - latencyNs) else { return }
        if let frame = standby?.advance(ptsUs: ptsUs) {
            hub.onFrame(frame)
            counts.withLock { $0.encoded += 1 }
        }
    }

    private func comeBack() {
        cameraStall.reset()
        renderFailures = 0
        encoderFailures = 0
        syncInputs()
        openEncoder()
        wantStandby()
        hold(afterNs: 0)
    }

    /// 待機の画を作り直す。大きさや絵が続けて変わるので、少し待ってまとめる。
    private func wantStandby() {
        guard session != nil else { return }
        standbyWanted = true
        standbyTimer?.cancel()
        standbyTimer = parts.queue.post(afterNs: standby == nil ? 0 : Self.standbyDelayNs) { [weak self] in self?.makeStandby() }
    }

    private var standbySpec: VideoSpec {
        var wanted = spec
        // 動かない絵なので、少ない量で足りる。
        wanted.bitrateKbps = min(wanted.bitrateKbps, 1_500)
        wanted.fps = min(wanted.fps, Self.basicFps)
        return wanted
    }

    private func makeStandby() {
        guard standbyWanted, session != nil, !background, !failed else { return }
        let wanted = standbySpec
        guard let job = SceneComposer.standbyJob(
            settings.standby, design: design, store: standbyArtworks, width: wanted.width, height: wanted.height
        ) else { return retryStandby(afterNs: 100 * Self.msNs) }
        standbyWanted = false
        let picture = settings.standby
        parts.renderer.render(job) { [weak self, queue = parts.queue] result in
            queue.post { [weak self] in self?.encodeStandby(result, wanted, picture) }
        }
    }

    private func retryStandby(afterNs: Int64) {
        standbyWanted = true
        standbyTimer?.cancel()
        standbyTimer = parts.queue.post(afterNs: afterNs) { [weak self] in self?.makeStandby() }
    }

    private func encodeStandby(_ result: RenderResult, _ spec: VideoSpec, _ picture: StandbyPicture) {
        guard session != nil, !background, !standbyWanted else { return }
        guard case .image(let image, _) = result, picture == settings.standby else { return retryStandby(afterNs: Self.standbyDelayNs) }
        // 符号化器をもう1つ、短いあいだだけ開く。配信の列を塞がないように、絵を描く列で行う。
        parts.worker.post { [weak self, queue = parts.queue, encoders = parts.encoders] in
            let collected = EncodedCollector()
            guard let encoding = try? encoders.open(spec, onOutput: collected.accept) else { return }
            let count = spec.fps * spec.keyFrameIntervalSec
            for i in 0..<count {
                try? encoding.encode(image, ptsUs: Int64(i) * 1_000_000 / Int64(spec.fps), forceKey: i == 0)
            }
            encoding.finish()
            let loop = collected.loop
            queue.post { [weak self] in
                guard let self, let loop, session != nil, !background else { return }
                standby = loop
            }
        }
    }
}
