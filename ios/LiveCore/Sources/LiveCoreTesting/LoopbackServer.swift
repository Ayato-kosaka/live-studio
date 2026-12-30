import Foundation
import LiveCore
import Synchronization

#if canImport(Glibc)
import Glibc
#else
import Darwin
#endif

/// この端末の中だけで待ち受ける、試験用の HTTP/1.1 サーバー。1つの接続で1つの要求だけを受ける。
/// 応答を少しずつ送る・途中で切る・黙る、を試験が決められるようにするためのもので、アプリには入れない。
package final class LoopbackServer: Sendable {
    package struct Request: Sendable {
        package let method: String
        package let path: String
        package let query: [String: String]
        /// 名前は小文字。
        package let headers: [String: String]
        package let body: Data
    }

    /// 応答の書き口。`handler` のスレッドの上で使う。
    package struct Response {
        fileprivate let socket: Int32

        /// 頭だけを送る。`length` が nil なら、続けて `send` で少しずつ送る（chunked）。
        package func head(_ status: Int, headers: [String: String] = [:], length: Int? = nil) throws {
            var all = headers
            all["Connection"] = "close"
            if let length { all["Content-Length"] = "\(length)" } else { all["Transfer-Encoding"] = "chunked" }
            let lines = all.map { "\($0.key): \($0.value)\r\n" }.sorted().joined()
            try write(Data("HTTP/1.1 \(status) X\r\n\(lines)\r\n".utf8))
        }

        package func send(_ data: Data) throws {
            try write(Data("\(String(data.count, radix: 16))\r\n".utf8) + data + Data("\r\n".utf8))
        }

        package func end() throws { try write(Data("0\r\n\r\n".utf8)) }

        /// 全部をまとめて送る。
        package func reply(_ status: Int, _ body: String, headers: [String: String] = [:]) throws {
            let data = Data(body.utf8)
            try head(status, headers: headers.merging(["Content-Type": "application/json"]) { $1 }, length: data.count)
            try write(data)
        }

        /// 相手が接続を閉じたか（送ってみずに分かる分だけ）。
        package var isClosedByPeer: Bool {
            var byte: UInt8 = 0
            return recv(socket, &byte, 1, peekWithoutWaiting) == 0
        }

        private func write(_ data: Data) throws {
            var rest = data[...]
            while !rest.isEmpty {
                let sent = rest.withUnsafeBytes { platformSend(socket, $0.baseAddress, $0.count, noSignal) }
                if sent <= 0 { throw ContractError("相手が切った") }
                rest = rest.dropFirst(sent)
            }
        }
    }

    /// 例 `http://127.0.0.1:40123`。
    package let origin: String
    private let listener: Int32
    private let stopped = Mutex(false)

    /// `handler` は接続ごとの別のスレッドで呼ぶ。待ってよい。投げたら、そのまま接続を切る。
    package init(_ handler: @escaping @Sendable (Request, Response) throws -> Void) throws {
        let listener = socket(AF_INET, streamSocket, 0)
        guard listener >= 0 else { throw ContractError("待ち受けを作れない") }
        var address = sockaddr_in()
        address.sin_family = sa_family_t(AF_INET)
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        let bound = withUnsafeMutablePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(listener, $0, length) == 0 && listen(listener, 64) == 0 && getsockname(listener, $0, &length) == 0
            }
        }
        guard bound else {
            close(listener)
            throw ContractError("待ち受けられない")
        }
        self.listener = listener
        origin = "http://127.0.0.1:\(UInt16(bigEndian: address.sin_port))"
        Thread.detachNewThread { [weak self] in
            while true {
                let connection = accept(listener, nil, nil)
                if connection < 0 { return }
                guard let self, !self.stopped.withLock({ $0 }) else {
                    close(connection)
                    return
                }
                #if !canImport(Glibc)
                var on: Int32 = 1
                setsockopt(connection, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
                #endif
                Thread.detachNewThread {
                    if let request = Self.read(connection) { try? handler(request, Response(socket: connection)) }
                    close(connection)
                }
            }
        }
    }

    deinit { stop() }

    package func stop() {
        let first = stopped.withLock { stopped in
            defer { stopped = true }
            return !stopped
        }
        guard first else { return }
        shutdown(listener, Int32(SHUT_RDWR))
        close(listener)
    }

    private static func read(_ connection: Int32) -> Request? {
        var received = Data()
        let blank = Data("\r\n\r\n".utf8)
        while received.range(of: blank) == nil {
            guard received.count < 1 << 20, let more = receive(connection) else { return nil }
            received += more
        }
        guard let end = received.range(of: blank) else { return nil }
        let lines = String(decoding: received[..<end.lowerBound], as: UTF8.self).components(separatedBy: "\r\n")
        let first = lines[0].split(separator: " ")
        guard first.count == 3, let url = URLComponents(string: String(first[1])) else { return nil }
        var headers: [String: String] = [:]
        for line in lines.dropFirst() {
            guard let colon = line.firstIndex(of: ":") else { continue }
            headers[line[..<colon].lowercased()] = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
        }
        var body = Data(received[end.upperBound...])
        while body.count < Int(headers["content-length"] ?? "0") ?? 0 {
            guard let more = receive(connection) else { return nil }
            body += more
        }
        let query = Dictionary((url.queryItems ?? []).map { ($0.name, $0.value ?? "") }, uniquingKeysWith: { $1 })
        return Request(method: String(first[0]), path: url.path, query: query, headers: headers, body: body)
    }

    private static func receive(_ connection: Int32) -> Data? {
        var buffer = [UInt8](repeating: 0, count: 16_384)
        let count = recv(connection, &buffer, buffer.count, 0)
        return count > 0 ? Data(buffer[..<count]) : nil
    }
}

#if canImport(Glibc)
private let streamSocket = Int32(SOCK_STREAM.rawValue)
/// 切れた相手に送っても、プロセスを落とす合図（SIGPIPE）を出さない。
private let noSignal = Int32(MSG_NOSIGNAL)
private let peekWithoutWaiting = Int32(MSG_PEEK | MSG_DONTWAIT)
#else
private let streamSocket = SOCK_STREAM
private let noSignal: Int32 = 0
private let peekWithoutWaiting = MSG_PEEK | MSG_DONTWAIT
#endif

#if canImport(Glibc)
private let platformSend = Glibc.send
#else
private let platformSend = Darwin.send
#endif
