import Foundation
import LiveCore

private func calendar(_ zone: TimeZone) -> Calendar {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = zone
    return calendar
}

private func date(_ epochMs: Int64) -> Date { Date(timeIntervalSince1970: Double(epochMs) / 1_000) }

private let weekdays = ["日", "月", "火", "水", "木", "金", "土"]

/// その時刻の、0〜24 の値。空の色を引くのに使う。
public func hourOf(epochMs: Int64, zone: TimeZone = .current) -> Double {
    let c = calendar(zone).dateComponents([.hour, .minute], from: date(epochMs))
    return Double(c.hour ?? 0) + Double(c.minute ?? 0) / 60
}

/// `12月29日（火）`。
public func dateText(epochMs: Int64, zone: TimeZone = .current) -> String {
    let c = calendar(zone).dateComponents([.month, .day, .weekday], from: date(epochMs))
    return "\(c.month ?? 0)月\(c.day ?? 0)日（\(weekdays[(c.weekday ?? 1) - 1])）"
}

/// 目盛りの下の日付。`30（水）`。
public func dayText(_ day: Date, zone: TimeZone = .current) -> String {
    let c = calendar(zone).dateComponents([.day, .weekday], from: day)
    return "\(c.day ?? 0)（\(weekdays[(c.weekday ?? 1) - 1])）"
}

/// 始まるまでの長さ。遠いほど、細かい単位は要らない。
public func untilText(ms: Int64) -> String {
    let minutes = ms / 60_000
    let (hours, days) = (minutes / 60, minutes / 1_440)
    return switch minutes {
    case ...0: "予定の時刻を過ぎました"
    case ..<60: "あと\(minutes)分"
    case ..<1_440: "あと\(hours)時間" + (minutes % 60 > 0 ? "\(minutes % 60)分" : "")
    case ..<(3 * 1_440): "あと\(days)日と\(hours % 24)時間"
    default: "あと\(days)日"
    }
}

// MARK: 記録の棒

/// 1本の棒。配信の始まりからの時刻の幅と、値。
public struct DayBar: Equatable, Sendable {
    public let fromMs, toMs, value: Int64

    public init(fromMs: Int64, toMs: Int64, value: Int64) {
        self.fromMs = fromMs
        self.toMs = toMs
        self.value = value
    }
}

/// 値の無い区切り（読まなかった間など）は、0 と見分けられるように、棒を作らずに空けておく。
public func dayBars(_ points: [InsightPoint], stepMs: Int64) -> [DayBar] { points.map { DayBar(fromMs: $0.atMs, toMs: $0.atMs + stepMs, value: $0.value) } }

/// 棒が細くなりすぎないように、いくつかの区切りをまとめて足す。
public func grouped(_ points: [InsightPoint], stepMs: Int64, most: Int64 = 40) -> [DayBar] {
    guard let last = points.last, stepMs > 0 else { return [] }
    let wide = stepMs * ((last.atMs / stepMs + most) / most)
    return Dictionary(grouping: points) { $0.atMs / wide }
        .map { index, group in DayBar(fromMs: index * wide, toMs: (index + 1) * wide, value: group.reduce(0) { $0 + $1.value }) }
        .sorted { $0.fromMs < $1.fromMs }
}

/// 横の目盛り。4つ前後に収まる、切りのよい時刻。`atMs` は配信の始まりから。
public func dayTicks(startedAtMs: Int64, lengthMs: Int64, zone: TimeZone = .current) -> [(atMs: Int64, text: String)] {
    let hour: Int64 = 3_600_000
    let each = [60_000, 300_000, 900_000, 1_800_000, hour, 3 * hour, 6 * hour].first { lengthMs / $0 <= 4 } ?? 12 * hour
    let offset = Int64(zone.secondsFromGMT(for: date(startedAtMs))) * 1_000
    let first = (startedAtMs + offset + each - 1) / each * each - offset
    return stride(from: first, through: startedAtMs + lengthMs, by: Int64.Stride(each)).map { at in
        let text = timeText(epochMs: at, zone: zone)
        return (at - startedAtMs, each >= hour ? text.prefix { $0 != ":" } + "時" : text)
    }
}

/// いちばん新しい月に配信した長さと回数。
public func latestMonth(_ recaps: [Recap], zone: TimeZone = .current) -> (month: Int, count: Int, durationMs: Int64)? {
    let months = recaps.map { calendar(zone).dateComponents([.year, .month], from: date($0.summary.header.startedAtEpochMs)) }
    guard let latest = months.max(by: { ($0.year ?? 0, $0.month ?? 0) < ($1.year ?? 0, $1.month ?? 0) }) else { return nil }
    let these = zip(months, recaps).filter { $0.0 == latest }.map(\.1)
    return (latest.month ?? 0, these.count, these.reduce(0) { $0 + $1.summary.durationMs })
}
