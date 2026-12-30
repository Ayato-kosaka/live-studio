import Foundation

/// 相手とのつながり1本（TCP か、その上の TLS）。**通信のうち、OS に触る部分はここだけ。**
///
/// iPhone では `NetworkByteChannel`（Network.framework）、試験では POSIX のソケットに差し替える。
/// 実装が守ること:
/// - `abort()` はどのスレッドから何度呼んでもよく、待っている `open`・`write`・`read` をすべて失敗で終わらせる
/// - 失敗は `ChannelError` で投げる。相手から届いた文を入れない
public protocol ByteChannel: AnyObject, Sendable {
    /// つなぐ。TLS なら証明書と名前の確認まで済ませる。
    func open() async throws

    /// 呼んだ順に送る。すぐ返り、OS に渡し終えたら（または失敗したら）`done` を1度だけ呼ぶ。
    /// `done` は、必ず別のスレッドから後で呼ぶ（この呼び出しの中から呼ぶと、呼んだ側の鍵で固まる）。
    func write(_ data: Data, done: @escaping @Sendable (ChannelError?) -> Void)

    /// 届いた分を返す。相手が行儀よく閉じたら nil。
    func read() async throws -> Data?

    /// これ以上送らないことを相手に知らせる。読む側は開いたまま。
    func finishWriting()

    /// 相手の住所。分からなければ nil。
    var remoteHost: String? { get }

    /// 使っていた回線が無くなったか。
    var isGone: Bool { get }

    func abort()
}

public enum ChannelError: Error, Equatable, Sendable, CustomStringConvertible {
    /// 証明書が正しくない・名前が違う。
    case untrusted
    /// つながらない・切れた。`reason` はこちらで決めた短い語だけ。
    case lost(String)

    public var description: String {
        switch self {
        case .untrusted: "untrusted"
        case .lost(let reason): reason
        }
    }
}

/// 送り先の住所からつながりを作る口。
public protocol ByteChannelFactory: Sendable {
    func make(host: String, port: Int, secure: Bool) -> any ByteChannel
}

/// 待ち受けの口。つながった相手1台ごとに `ByteChannel` を渡す（`open()` を呼ぶと読み書きできる）。
public protocol ByteListener: AnyObject, Sendable {
    /// 待ち受けを始め、実際の番号を返す。`port` が使われていたら投げる。
    func start(port: Int, onAccept: @escaping @Sendable (any ByteChannel) -> Void) async throws -> Int

    /// 待ち受けが続けられなくなったら（回線が変わった・OS に止められた）終わる。`close` でも終わる。
    func waitUntilStopped() async

    func close()
}
