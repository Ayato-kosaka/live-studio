/// 記録を1行ずつ受け取って `SessionSummary` を作る。行を持たないので、24時間でも使うメモリは変わらない。
public struct SummaryAccumulator: Sendable {
    private static let maxGapMs: Int64 = 5_000

    private let header: SessionHeader
    private var lastAtMs: Int64 = 0
    private var samples: Int64 = 0
    private var fpsTotal = 0.0
    private var connectedSamples: Int64 = 0
    private var kbpsTotal: Int64 = 0
    private var previous: MetricSample?
    private var everConnected = false
    private var disconnectsBySample = 0
    private var disconnectsByMark = 0
    private var disconnectedMs: Int64 = 0
    private var droppedByEncoder: Int64 = 0
    private var droppedByNetwork: Int64 = 0
    private var maxBatteryC: Float?
    private var firstPercent: Int?
    private var lastPercent: Int?
    private var severeMs: Int64?
    private var peakViewers: Int64?
    private var chatReceived: Int64 = 0

    public init(header: SessionHeader) {
        self.header = header
    }

    public mutating func add(_ record: LogRecord) {
        switch record {
        case .header:
            break
        case .mark(let mark):
            lastAtMs = max(lastAtMs, mark.atMs)
            if mark.kind == .disconnected { disconnectsByMark += 1 }
        case .sample(let sample):
            add(sample)
        }
    }

    private mutating func add(_ sample: MetricSample) {
        let before = previous
        previous = sample
        lastAtMs = max(lastAtMs, sample.atMs)
        samples += 1
        fpsTotal += Double(sample.encodedFps)
        // 記録が飛んだ（端末が眠った など）間のことは分からないので、続いていたとはみなさない。
        let elapsed = before.map { min(max(sample.atMs &- $0.atMs, 0), Self.maxGapMs) } ?? 0

        if sample.connected {
            everConnected = true
            connectedSamples += 1
            kbpsTotal &+= Int64(sample.sentKbps)
        } else if everConnected {
            disconnectedMs += elapsed
            if before?.connected == true { disconnectsBySample += 1 }
        }
        droppedByEncoder = max(droppedByEncoder, sample.droppedByEncoder)
        droppedByNetwork = max(droppedByNetwork, sample.droppedByNetwork)
        if let battery = sample.batteryC { maxBatteryC = max(maxBatteryC ?? battery, battery) }
        if let percent = sample.batteryPercent {
            firstPercent = firstPercent ?? percent
            lastPercent = percent
        }
        if let status = sample.thermalStatus { severeMs = (severeMs ?? 0) + (status >= .severe ? elapsed : 0) }
        if let viewers = sample.viewers { peakViewers = max(peakViewers ?? viewers, viewers) }
        chatReceived = max(chatReceived, sample.chatReceived)
    }

    public func summary() -> SessionSummary {
        SessionSummary(
            header: header,
            durationMs: lastAtMs,
            sampleCount: samples,
            // 切れていた間を入れると、つながっていた間の画質が分からなくなる。切れた長さは別の欄にある。
            averageKbps: connectedSamples == 0 ? 0 : Int(kbpsTotal / connectedSamples),
            averageFps: samples == 0 ? 0 : Float(fpsTotal / Double(samples)),
            // 1秒より短い途切れは計測の行に出ないので、印の数と比べて多い方を採る。
            disconnects: max(disconnectsBySample, disconnectsByMark),
            disconnectedMs: disconnectedMs,
            droppedByEncoder: droppedByEncoder,
            droppedByNetwork: droppedByNetwork,
            maxBatteryC: maxBatteryC,
            // 充電しながらで増えたときは、使った量を 0 とする。
            batteryPercentUsed: firstPercent.flatMap { first in lastPercent.map { max(first &- $0, 0) } },
            severeMs: severeMs,
            peakViewers: peakViewers,
            chatReceived: chatReceived
        )
    }
}
