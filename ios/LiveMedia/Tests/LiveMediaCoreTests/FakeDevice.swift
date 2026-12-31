import Foundation
import LiveCore
import LiveCoreTesting
import LiveStream
import Synchronization
@testable import LiveMediaCore

/// 時刻を手で進める端末。列に積まれた仕事は、`advance` のあいだに順番どおり走る。
final class World: WorkQueue, LiveClock, @unchecked Sendable {
    private let lock = NSLock()
    private var now: Int64 = 10_000_000_000
    private var last = 0
    private var jobs: [(atNs: Int64, id: Int, ticket: WorkTicket, work: @Sendable () -> Void)] = []

    var nowNs: Int64 { lock.withLock { now } }
    func monotonicMs() -> Int64 { nowNs / 1_000_000 }
    func epochMs() -> Int64 { 1_798_632_000_000 + monotonicMs() }

    func sleep(ms: Int64) async throws {
        try Task.checkCancellation()
        // 取り消しは、時刻が来たときに見る。試験の中では時刻がすぐ進む。
        await withCheckedContinuation { done in post(afterNs: ms * 1_000_000) { done.resume() } }
        try Task.checkCancellation()
    }

    func post(_ work: @escaping @Sendable () -> Void) { post(afterNs: 0, work) }

    @discardableResult
    func post(afterNs: Int64, _ work: @escaping @Sendable () -> Void) -> WorkTicket {
        let ticket = WorkTicket()
        lock.withLock {
            last += 1
            jobs.append((now + max(0, afterNs), last, ticket, work))
        }
        return ticket
    }

    private func takeDue(_ untilNs: Int64) -> (ticket: WorkTicket, work: @Sendable () -> Void)? {
        lock.withLock {
            guard let i = jobs.indices.min(by: { (jobs[$0].atNs, jobs[$0].id) < (jobs[$1].atNs, jobs[$1].id) }), jobs[i].atNs <= untilNs else { return nil }
            now = max(now, jobs[i].atNs)
            let job = jobs.remove(at: i)
            return (job.ticket, job.work)
        }
    }

    /// 終わるまでに積まれた分も走らせる。
    func advance(_ ms: Int64 = 0) {
        let until = nowNs + ms * 1_000_000
        while let job = takeDue(until) { job.ticket.run(job.work) }
        lock.withLock { now = max(now, until) }
    }

    /// 待つ処理を、列を回しながら終わらせる。`stepMs` を渡せば、時刻も進める。
    func finish<T: Sendable>(stepMs: Int64 = 0, _ work: @escaping @Sendable () async throws -> T) async throws -> T {
        let done = Mutex<Result<T, any Error>?>(nil)
        let task = Task {
            do { let value = try await work(); done.withLock { $0 = .success(value) } } catch { done.withLock { $0 = .failure(error) } }
        }
        while true {
            if let result = done.withLock({ $0 }) { return try result.get() }
            advance(stepMs)
            try await Task.sleep(for: .microseconds(200))
            if Task.isCancelled { task.cancel() }
        }
    }
}

final class FakeImage: MediaImage {
    let width: Int
    let height: Int
    let label: String
    let job: RenderJob?

    init(_ width: Int, _ height: Int, _ label: String = "", job: RenderJob? = nil) {
        (self.width, self.height, self.label, self.job) = (width, height, label, job)
    }
}

final class FakeCameras: CameraDriver {
    struct State {
        var onEvent: (@Sendable (CameraEvent) -> Void)?
        var request: CameraRequest?
        var requests: [CameraRequest] = []
        var restarts = 0
        var permission = true
        var together = true
        var silent = false
        var closed = 0
    }

    let state = Mutex(State())

    var cameras: [CameraCapabilities] { [.init(facing: .back, maxZoom: 8), .init(facing: .front)] }
    var frontAndBackTogether: Bool { state.withLock { $0.together } }
    var hasPermission: Bool { state.withLock { $0.permission } }

    func open(_ orientation: Orientation, onEvent: @escaping @Sendable (CameraEvent) -> Void) { state.withLock { $0.onEvent = onEvent } }

    func apply(_ request: CameraRequest) {
        state.withLock {
            $0.request = request
            $0.requests.append(request)
        }
    }

    func restart() { state.withLock { $0.restarts += 1 } }

    func close() async {
        state.withLock {
            $0.onEvent = nil
            $0.closed += 1
        }
    }

    func emit(_ event: CameraEvent) { state.withLock { $0.onEvent }?(event) }

    /// 開いているカメラから1コマずつ届く。
    func shoot(_ atNs: Int64) {
        let (open, silent) = state.withLock { ($0.request?.plan.open ?? [], $0.silent) }
        if silent { return }
        for facing in open.sorted(by: { $0.rawValue < $1.rawValue }) {
            emit(.frame(facing, FakeImage(1_080, 1_920, facing.rawValue), SourceShape(width: 1_080, height: 1_920, rotationDeg: 0, mirrored: false), atNs: atNs))
        }
    }
}

final class FakeRenderer: VideoRenderer {
    enum Mode { case fine, failing, suspended, stuck }

    struct State {
        var mode = Mode.fine
        var jobs: [RenderJob] = []
        var stuck: [@Sendable (RenderResult) -> Void] = []
        var sheets: [SheetJob] = []
    }

    let state = Mutex(State())
    private let world: World

    init(_ world: World) { self.world = world }

    func makeImage(_ picture: PaintedPicture) -> (any MediaImage)? {
        FakeImage(picture.width, picture.height, String(decoding: picture.bgra, as: UTF8.self))
    }

    func render(_ job: RenderJob, done: @escaping @Sendable (RenderResult) -> Void) {
        let mode = state.withLock { state in
            state.jobs.append(job)
            if state.mode == .stuck { state.stuck.append(done) }
            return state.mode
        }
        switch mode {
        case .fine: world.post(afterNs: 5_000_000) { done(.image(FakeImage(job.width, job.height, "canvas", job: job), ms: 5)) }
        case .failing: world.post(afterNs: 1_000_000) { done(.failed) }
        case .suspended: world.post { done(.suspended) }
        case .stuck: break
        }
    }

    func read(_ job: SheetJob, done: @escaping @Sendable ([UInt8]?) -> Void) {
        let works = state.withLock { state in
            state.sheets.append(job)
            return state.mode == .fine
        }
        world.post(afterNs: 5_000_000) { done(works ? [UInt8](repeating: 128, count: FaceNetShape.meshSize * job.rows * 4) : nil) }
    }

    var lastJob: RenderJob? { state.withLock { $0.jobs.last } }
}

extension RenderJob {
    /// 奥から順の、絵の名前。
    var labels: [String] { items.compactMap { ($0.image as? FakeImage)?.label } }
}

/// 絵の中身を、名前だけにする。
struct FakePainter: ArtworkPainter {
    let animations = Animations()

    final class Animations: Sendable {
        /// 名前 → コマごとの長さ。
        let delays = Mutex<[String: [Int]]>([:])
        let decoded = Mutex<[String: Int]>([:])
    }

    func paint(_ artwork: Artwork) -> PaintedPicture? {
        let label = switch artwork {
        case .image(let id): "image:\(id)"
        case .text(let art): "text:\(art.lines.heading ?? "")\(art.lines.body)"
        case .emoji(let emoji): "emoji:\(emoji)"
        case .solid(let color): "solid:\(color)"
        }
        return label == "image:broken" ? nil : PaintedPicture(width: 100, height: 100, bgra: Data(label.utf8), content: .full)
    }

    func animation(assetId: String) -> (any AnimationFrames)? {
        animations.delays.withLock { $0[assetId] }.map { Frames(assetId, $0, animations) }
    }

    private final class Frames: AnimationFrames, @unchecked Sendable {
        private let id: String
        private let delays: [Int]
        private let store: Animations
        private var at = 0

        init(_ id: String, _ delays: [Int], _ store: Animations) { (self.id, self.delays, self.store) = (id, delays, store) }

        func next() -> (picture: PaintedPicture, delayMs: Int)? {
            defer { at += 1 }
            store.decoded.withLock { $0[id, default: 0] += 1 }
            return (PaintedPicture(width: 10, height: 10, bgra: Data("\(id)#\(at % delays.count)".utf8)), delays[at % delays.count])
        }
    }
}

final class FakeEncoders: VideoEncoderFactory {
    struct State {
        var opened: [VideoSpec] = []
        var live: [FakeEncoder] = []
        /// 同じ時に開いていた数の最大。
        var most = 0
        var refuses: @Sendable (VideoSpec) -> Bool = { _ in false }
        var mute: @Sendable (VideoSpec) -> Bool = { _ in false }
    }

    let state = Mutex(State())
    let supportsHevc = true

    func open(_ spec: VideoSpec, onOutput: @escaping @Sendable (EncoderOutput) -> Void) throws -> any VideoEncoding {
        try state.withLock { state in
            state.opened.append(spec)
            if state.refuses(spec) { throw EngineFailure.encoder }
            let encoder = FakeEncoder(spec, mute: state.mute(spec), self, onOutput)
            state.live.append(encoder)
            state.most = max(state.most, state.live.count)
            return encoder
        }
    }

    /// 配信に使っている符号化器（待機の画のためのものを除く）。
    var current: FakeEncoder? { state.withLock { $0.live.last } }
}

/// 大きさを読み取れる、本物の書き方の SPS（ISO/IEC 14496-10 の 7.3.2.1）。`tag` は、ほかの条件のものと見分けるための印。
func realSps(_ width: Int, _ height: Int, tag: Int) -> Data {
    var bits = ""
    func fixed(_ value: Int, _ count: Int) { bits += String(repeating: "0", count: count - String(value, radix: 2).count) + String(value, radix: 2) }
    func golomb(_ value: Int) {
        let text = String(value + 1, radix: 2)
        bits += String(repeating: "0", count: text.count - 1) + text
    }
    for byte in [0x67, 0x42, tag, 0x1F] { fixed(byte, 8) }
    let (across, down) = ((width + 15) / 16, (height + 15) / 16)
    for value in [0, 0, 2, 1] { golomb(value) }
    fixed(0, 1)
    golomb(across - 1)
    golomb(down - 1)
    fixed(0b111, 3)
    for value in [0, (across * 16 - width) / 2, 0, (down * 16 - height) / 2] { golomb(value) }
    fixed(0b01, 2)
    while bits.count % 8 != 0 { bits += "0" }
    let all = Array(bits)
    return Data(stride(from: 0, to: all.count, by: 8).map { UInt8(String(all[$0..<$0 + 8]), radix: 2)! })
}

final class FakeEncoder: VideoEncoding, @unchecked Sendable {
    let spec: VideoSpec
    var bitrates: [Int] = []
    var fails = false
    private let mute: Bool
    private let owner: FakeEncoders
    private let onOutput: @Sendable (EncoderOutput) -> Void
    private var lastPts: Int64 = -1
    private var count = 0

    init(_ spec: VideoSpec, mute: Bool, _ owner: FakeEncoders, _ onOutput: @escaping @Sendable (EncoderOutput) -> Void) {
        (self.spec, self.mute, self.owner, self.onOutput) = (spec, mute, owner, onOutput)
    }

    func encode(_ image: any MediaImage, ptsUs: Int64, forceKey: Bool) throws {
        precondition(ptsUs > lastPts && image.width == spec.width && image.height == spec.height)
        lastPts = ptsUs
        if fails { throw EngineFailure.encoder }
        if mute { return }
        let key = count == 0 || forceKey
        if count == 0 {
            onOutput(.format(try! VideoFormat(
                width: spec.width, height: spec.height, fps: spec.fps, bitrateKbps: spec.bitrateKbps, sps: realSps(spec.width, spec.height, tag: spec.fps), pps: Data([0x68, 1])
            )))
        }
        count += 1
        let label = Data(((image as? FakeImage)?.job?.labels ?? []).joined(separator: ",").utf8)
        onOutput(.frame(try! EncodedFrame(kind: .video, data: Data([0, 0, 0, 1, key ? 0x65 : 0x41]) + label, ptsUs: ptsUs, isKeyFrame: key)))
    }

    func setBitrate(kbps: Int) { bitrates.append(kbps) }

    func finish() { owner.state.withLock { $0.live.removeAll { $0 === self } } }

    func breakDown() { onOutput(.failed) }
}

final class FakeFeed: VideoFeed {
    let state = Mutex((onEvent: (@Sendable (FeedEvent) -> Void)?.none, opens: 0, closes: 0))
    let onRelay = Mutex<(@Sendable (RelayEvent) -> Void)?>(nil)

    func relay(onEvent: @escaping @Sendable (RelayEvent) -> Void) { onRelay.withLock { $0 = onEvent } }

    func open(onEvent: @escaping @Sendable (FeedEvent) -> Void) {
        state.withLock {
            $0.onEvent = onEvent
            $0.opens += 1
        }
    }

    func close() {
        state.withLock {
            $0.onEvent = nil
            $0.closes += 1
        }
        onRelay.withLock { $0 = nil }
    }

    func emit(_ event: FeedEvent) { state.withLock { $0.onEvent }?(event) }
}

final class FakePreview: PreviewOutput {
    let state = Mutex((shown: 0, cleared: 0))
    let last = Mutex<RenderJob?>(nil)

    func show(_ image: any MediaImage) {
        state.withLock { $0.shown += 1 }
        last.withLock { $0 = (image as? FakeImage)?.job }
    }
    func clear() { state.withLock { $0.cleared += 1 } }
}

struct NoAssets: AssetResolver {
    func resolve(_ assetId: String) -> URL? { assetId == "missing" ? nil : URL(fileURLWithPath: "/\(assetId)") }
}

/// 名前で種類を決める: `.png` は画像、`.m4a` は音、`.mp4` は動画。`bad` は読めない。
final class FakeMedia: MediaReader {
    let played = Collected<String>()

    func kind(of file: URL) -> MediaKind? {
        if file.lastPathComponent.hasPrefix("bad") { return nil }
        return ["png": .still, "m4a": .sound, "mp4": .video][file.pathExtension]
    }

    func play(
        _ file: URL, kind: MediaKind, fromMs: Int64, ring: PcmRing, onFrame: (any MediaImage, SourceShape) -> Void, stop: () -> Bool
    ) throws -> Int64? {
        played.append("\(file.lastPathComponent)@\(fromMs)")
        if file.lastPathComponent.hasPrefix("torn") { throw EngineFailure.feed }
        // 1度目だけ、頼んでいないのに OS に止められる。
        if file.lastPathComponent.hasPrefix("taken"), fromMs == 0 { return 40 }
        if kind == .video { onFrame(FakeImage(1_920, 1_080, file.lastPathComponent), SourceShape(width: 1_920, height: 1_080, rotationDeg: 0, mirrored: false)) }
        // 10ミリ秒ずつ。`long` は、止めるまで終わらない。
        for i in 1...(file.lastPathComponent.hasPrefix("long") ? 100_000 : 4) {
            if stop() { return fromMs + Int64(i) * 10 }
            guard kind == .video || ring.write([Float](repeating: 0.25, count: 480 * 2), count: 480) else { return fromMs + Int64(i) * 10 }
            Thread.sleep(forTimeInterval: 0.01)
        }
        return nil
    }

    func load(_ file: URL, maxFrames: Int) throws -> [Float] { [Float](repeating: 0.5, count: 4_800 * 2) }
}

func quality(
    _ resolution: Resolution = .p1080, fps: Int = 30, kbps: Int = 6_000, level: ThermalLevel = .normal, preview: PreviewMode = .full, beauty: BeautyCap = .full
) -> QualityState {
    QualityState(thermalLevel: level, resolution: resolution, fps: fps, videoBitrateKbps: kbps, widgetFps: 15, beauty: beauty, preview: preview)
}
