import Foundation

/// 相手の言うことが RTMP の決まりに合わない。`what` はこちらで決めた短い語だけで、届いた中身を入れない。
struct ProtocolError: Error, Equatable, CustomStringConvertible {
    let what: String

    init(_ what: String) { self.what = what }

    var description: String { "RTMP の手順が合わない: \(what)" }
}

/// 命令の中身だけが読めない。次のメッセージからはまた読める。
struct AmfError: Error, Equatable, CustomStringConvertible {
    let what: String

    init(_ what: String) { self.what = what }

    var description: String { "命令が読めない: \(what)" }
}

/// 接続の失敗。文に載せるのは `failure` と `reason`（こちらで決めた語か、記号を除いた状態コード）だけ。
/// サーバーは説明の文に配信キーを入れて返すことがあるので、届いた文はどこにも残さない。
struct PublishError: Error, Equatable, CustomStringConvertible {
    let failure: PublishFailure
    let reason: String

    init(_ failure: PublishFailure, _ reason: String) {
        self.failure = failure
        self.reason = reason
    }

    var description: String { "送信できない: \(failure.rawValue) (\(reason))" }

    /// 起きた失敗を、再接続の判断に使う3つに分ける。
    init(_ error: any Error) {
        switch error {
        case let error as PublishError: self = error
        case let error as ChannelError: self.init(error == .untrusted ? .tls : .network, "\(error)")
        case let error as ProtocolError: self.init(.network, error.what)
        case let error as AmfError: self.init(.network, error.what)
        default: self.init(.network, "unknown")
        }
    }
}

/// 状態コード（例 `NetStream.Publish.BadName`）だけを残す。形が違うもの・配信キーを含むものは捨てる。
func safeStatusCode(_ code: AmfValue?, streamKey: String) -> String {
    guard case .string(let text)? = code else { return "no-code" }
    let looksLikeCode = text.utf8.count <= 64 && text.utf8.allSatisfy { byte in
        (0x41...0x5A).contains(byte) || (0x61...0x7A).contains(byte) || byte == 0x2E
    }
    return looksLikeCode && !text.contains(streamKey) ? text : "unreadable-code"
}
