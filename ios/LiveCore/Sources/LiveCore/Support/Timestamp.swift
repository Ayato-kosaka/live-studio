import Foundation

/// YouTube の時刻（RFC 3339。例 `2026-12-30T10:00:00.250Z`）と、壁時計のミリ秒の行き来。
/// コメント1件ごとに読むので、重い日付の部品を使わずに自分で計算する。
enum Timestamp {
    /// 読めなければ nil。ミリ秒より細かい桁は切り捨てる。
    static func parse(_ text: String?) -> Int64? {
        guard let text else { return nil }
        let bytes = Array(text.utf8)

        func number(_ from: Int, _ count: Int) -> Int64? {
            guard from + count <= bytes.count else { return nil }
            var value: Int64 = 0
            for byte in bytes[from..<(from + count)] {
                guard let digit = digit(byte) else { return nil }
                value = value * 10 + digit
            }
            return value
        }
        func at(_ index: Int, _ allowed: Character...) -> Bool {
            index < bytes.count && allowed.contains(Character(UnicodeScalar(bytes[index])))
        }

        guard let year = number(0, 4), at(4, "-"), let month = number(5, 2), at(7, "-"), let day = number(8, 2),
              at(10, "T", "t"), let hour = number(11, 2), at(13, ":"), let minute = number(14, 2),
              at(16, ":"), let second = number(17, 2),
              (1...12).contains(month), day >= 1, day <= days(in: month, of: year),
              hour < 24, minute < 60, second < 60
        else { return nil }

        var index = 19
        var millis: Int64 = 0
        if at(index, ".") {
            index += 1
            let start = index
            while index < bytes.count, let digit = digit(bytes[index]) {
                switch index - start {
                case 0: millis += digit * 100
                case 1: millis += digit * 10
                case 2: millis += digit
                default: break
                }
                index += 1
            }
            if index == start { return nil }
        }

        var offsetMinutes: Int64 = 0
        if at(index, "Z", "z") {
            guard index + 1 == bytes.count else { return nil }
        } else {
            guard at(index, "+", "-"), let h = number(index + 1, 2), at(index + 3, ":"), let m = number(index + 4, 2),
                  h < 24, m < 60, index + 6 == bytes.count
            else { return nil }
            offsetMinutes = (at(index, "-") ? -1 : 1) * (h * 60 + m)
        }
        let seconds = daysFromEpoch(year, month, day) * 86_400 + hour * 3_600 + (minute - offsetMinutes) * 60 + second
        return seconds * 1_000 + millis
    }

    /// 秒までに切る。YouTube は秒より細かい予定時刻を持たない。
    static func format(_ epochMs: Int64) -> String {
        let seconds = (Double(epochMs) / 1_000).rounded(.down)
        return Date(timeIntervalSince1970: seconds).ISO8601Format()
    }

    private static func digit(_ byte: UInt8) -> Int64? {
        (UInt8(ascii: "0")...UInt8(ascii: "9")).contains(byte) ? Int64(byte - UInt8(ascii: "0")) : nil
    }

    private static func days(in month: Int64, of year: Int64) -> Int64 {
        switch month {
        case 2: (year % 4 == 0 && year % 100 != 0) || year % 400 == 0 ? 29 : 28
        case 4, 6, 9, 11: 30
        default: 31
        }
    }

    /// 1970-01-01 からの日数（グレゴリオ暦）。3月を年の始めとして数えると、うるう日が年の終わりに来て式が1本になる。
    private static func daysFromEpoch(_ year: Int64, _ month: Int64, _ day: Int64) -> Int64 {
        let y = month <= 2 ? year - 1 : year
        let m = month <= 2 ? month + 9 : month - 3
        let dayOfYear = (153 * m + 2) / 5 + day - 1
        return 365 * y + y / 4 - y / 100 + y / 400 + dayOfYear - 719_468
    }
}
