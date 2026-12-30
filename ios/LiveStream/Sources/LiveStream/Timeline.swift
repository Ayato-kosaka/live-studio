import LiveCore

/// フレームの時刻を、送る時刻（ミリ秒）に直す。接続をまたいで1つを使い続ける。
///
/// 切れているあいだも元の時刻は進むので、つなぎ直した後は自然に続きになる。
/// 符号化器の作り直しで元の時刻が 0 に戻ったときだけ、ずらして続きにつなげる（戻った時刻を送ると、受け手が絵を捨てる）。
///
/// 戻ったかどうかは、映像と音をそれぞれの前の時刻と比べて決める。互いに比べると、熱などで片方だけが遅れて出てきたのを
/// 作り直しと取り違え、遅れるたびに配信の時刻が先へ飛ぶ。
struct Timeline {
    private static let restartUs: Int64 = 2_000_000
    private static let minGapUs: Int64 = 20_000

    /// 映像・音のどちらか片方の、元の時刻とずらす量。
    private struct Track {
        var lastUs: Int64 = -1
        var offsetUs: Int64 = 0
        var lastMs: Int64 = -1
    }

    private var offsetUs: Int64 = 0
    private var newestUs: Int64 = -1
    private var newestAtMs: Int64 = 0
    private var tracks: [EncodedFrame.Kind: Track] = [:]

    mutating func map(_ kind: EncodedFrame.Kind, ptsUs: Int64, nowMs: Int64) -> Int64 {
        var track = tracks[kind] ?? Track()
        if track.offsetUs != offsetUs {
            // もう片方が先に作り直された。前の回の残りか、新しい回の始まりかは、続きとして近い方で決める。
            let isFresh = abs(ptsUs + offsetUs - newestUs) < abs(ptsUs + track.offsetUs - newestUs)
            if track.lastUs < 0 || ptsUs < track.lastUs || isFresh { track.offsetUs = offsetUs }
        } else if track.lastUs >= 0, ptsUs < track.lastUs - Self.restartUs {
            offsetUs = newestUs + max((nowMs - newestAtMs) * 1_000, Self.minGapUs) - ptsUs
            track.offsetUs = offsetUs
        }
        track.lastUs = ptsUs
        let us = ptsUs + track.offsetUs
        if us > newestUs {
            newestUs = us
            newestAtMs = nowMs
        }
        track.lastMs = max(us / 1_000, track.lastMs)
        tracks[kind] = track
        return track.lastMs
    }
}
