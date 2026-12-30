import LiveCore

/// 1分ぶんの計測（`session_minute` の1行）。
struct SessionMinute: Equatable, Sendable {
    let index: Int64
    var sampleCount = 0
    var connectedSec = 0
    var averageKbps = 0
    var averageFps = 0.0
    var maxQueuedMs: Int64 = 0
    var droppedByEncoder: Int64 = 0
    var droppedByNetwork: Int64 = 0
    var resolution = Resolution.p1080
    var targetFps = 0
    var thermalLevel = ThermalLevel.normal
    var maxBatteryC: Float?
    var batteryPercent: Int?
    var averageCpuPercent: Double?
    var maxMemoryMb: Int?
    var networkKind: NetworkKind?
}

/// 1秒ごとの計測を1分にまとめる。
public struct MinuteRecorder: Sendable {
    static let minuteMs: Int64 = 60_000

    private var now: SessionMinute?
    private var kbps: Int64 = 0
    private var fps = 0.0
    private var cpu = 0.0
    private var cpuCount = 0
    /// その分に入る前と、いまの累計。
    private var encoder = Dropped()
    private var network = Dropped()
    private var done: [SessionMinute] = []

    /// 累計から、その分に増えた数を出す。映像を作り直すと累計は 0 に戻る。
    private struct Dropped {
        var last: Int64 = 0
        var inMinute: Int64 = 0

        mutating func add(_ total: Int64) {
            inMinute += total >= last ? total - last : total
            last = total
        }
    }

    public init() {}

    public mutating func add(_ sample: MetricSample) {
        let sample = sample.forRecord()
        let index = max(sample.atMs, 0) / Self.minuteMs
        if let now, now.index != index { finish() }
        var minute = now ?? SessionMinute(index: index)
        minute.sampleCount += 1
        fps += Double(sample.encodedFps)
        if sample.connected {
            minute.connectedSec += 1
            kbps += Int64(sample.sentKbps)
        }
        minute.maxQueuedMs = max(minute.maxQueuedMs, sample.queuedMs)
        encoder.add(sample.droppedByEncoder)
        network.add(sample.droppedByNetwork)
        minute.resolution = sample.quality.resolution
        minute.targetFps = sample.quality.fps
        minute.thermalLevel = max(minute.thermalLevel, sample.quality.thermalLevel)
        if let battery = sample.batteryC { minute.maxBatteryC = max(minute.maxBatteryC ?? battery, battery) }
        minute.batteryPercent = sample.batteryPercent ?? minute.batteryPercent
        if let percent = sample.cpuPercent {
            cpu += Double(percent)
            cpuCount += 1
        }
        if let memory = sample.memoryMb { minute.maxMemoryMb = max(minute.maxMemoryMb ?? memory, memory) }
        minute.networkKind = sample.network ?? minute.networkKind
        now = minute
    }

    /// 途中の分を締める。終えるときに呼ぶ。
    public mutating func finish() {
        guard var minute = now else { return }
        minute.averageKbps = minute.connectedSec == 0 ? 0 : Int(kbps / Int64(minute.connectedSec))
        minute.averageFps = fps / Double(minute.sampleCount)
        minute.averageCpuPercent = cpuCount == 0 ? nil : cpu / Double(cpuCount)
        minute.droppedByEncoder = encoder.inMinute
        minute.droppedByNetwork = network.inMinute
        done.append(minute)
        (now, kbps, fps, cpu, cpuCount) = (nil, 0, 0, 0, 0)
        encoder.inMinute = 0
        network.inMinute = 0
    }

    /// 締めた分を取り出す。
    mutating func take() -> [SessionMinute] {
        defer { done = [] }
        return done
    }

    /// 書けなかった分を戻す。空きが無いまま何日も続いても増え続けないように、古い方から捨てる。
    mutating func keep(_ minutes: [SessionMinute]) { done = Array((minutes + done).suffix(1_440)) }
}

/// 1分ぶんの反応（`youtube_minute` の1行）。
struct YouTubeMinute: Equatable, Sendable {
    let index: Int64
    var viewersMax: Int64?
    var likesLast: Int64?
    var chatCount: Int64 = 0
}

/// 視聴者数・高評価・コメントの数を1分ごとに数える。本文と投稿した人は持たない。
public struct ReactionRecorder: Sendable {
    /// これより長い配信は、最後の分にまとめ続ける（時計が飛んだときに増え続けないように）。
    private static let maxMinutes: Int64 = 30 * 24 * 60

    private let startedAtEpochMs: Int64
    private let slackMs: Int64
    private var minutes: [Int64: YouTubeMinute] = [:]
    private var unsaved: Set<Int64> = []

    /// 数え方は `InsightsRecorder` と同じ（始める `slackMs` より前の投稿は数えない）。
    public init(startedAtEpochMs: Int64, slackMs: Int64 = 10_000) {
        self.startedAtEpochMs = startedAtEpochMs
        self.slackMs = slackMs
    }

    public mutating func accept(_ events: [ChatEvent], nowEpochMs: Int64) {
        for event in events where event.publishedAtMs >= startedAtEpochMs - slackMs && (event.isText || event.isSupport) {
            change(atEpochMs: min(event.publishedAtMs, nowEpochMs)) { $0.chatCount += 1 }
        }
    }

    public mutating func statistics(atEpochMs: Int64, viewers: Int64?, likes: Int64?) {
        guard viewers != nil || likes != nil else { return }
        change(atEpochMs: atEpochMs) { minute in
            if let viewers { minute.viewersMax = max(minute.viewersMax ?? viewers, viewers) }
            minute.likesLast = likes ?? minute.likesLast
        }
    }

    private mutating func change(atEpochMs: Int64, _ change: (inout YouTubeMinute) -> Void) {
        let index = min(max(atEpochMs - startedAtEpochMs, 0) / MinuteRecorder.minuteMs, Self.maxMinutes)
        change(&minutes[index, default: YouTubeMinute(index: index)])
        unsaved.insert(index)
    }

    mutating func take() -> [YouTubeMinute] {
        defer { unsaved = [] }
        return unsaved.sorted().compactMap { minutes[$0] }
    }

    mutating func keep(_ rows: [YouTubeMinute]) { unsaved.formUnion(rows.map(\.index)) }
}
