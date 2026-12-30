import Foundation
import LiveCore

#if canImport(Glibc)
import Glibc
#else
import Darwin
#endif

/// 擬似の取得口からだけ読む、最小の `HTTPTransport`（GET と chunked だけ）。
///
/// Linux の `URLSession` は、応答を待つあいだ、送信できる印を受け取り続けて1コアの大半を使う（iPhone の `URLSession` とは別の実装）。
/// それが混ざると、窓口そのものの負荷が見えないので、負荷試験で並べて測るために使う。
struct SocketTransport: HTTPTransport {
    func open(_ request: HTTPRequest) async throws -> HTTPResponse {
        guard let url = URLComponents(string: request.url), url.host == "127.0.0.1", let port = url.port, request.method == .get else {
            throw HTTPFailure.connection
        }
        let connection = socket(AF_INET, streamSocket, 0)
        var address = sockaddr_in()
        address.sin_family = sa_family_t(AF_INET)
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        address.sin_port = in_port_t(port).bigEndian
        let connected = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                connect(connection, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) == 0
            }
        }
        let headers = request.headers.map { "\($0.key): \($0.value)\r\n" }.joined()
        let head = Data("GET \(url.percentEncodedPath)?\(url.percentEncodedQuery ?? "") HTTP/1.1\r\n\(headers)\r\n".utf8)
        guard connected, head.withUnsafeBytes({ platformSend(connection, $0.baseAddress, $0.count, noSignal) }) == head.count else {
            close(connection)
            throw HTTPFailure.connection
        }
        var reader = Reader(connection: connection)
        guard let first = reader.line(), let status = Int(first.split(separator: " ").dropFirst().first ?? "") else {
            close(connection)
            throw HTTPFailure.connection
        }
        while let line = reader.line(), !line.isEmpty {}

        let (body, output) = AsyncThrowingStream.makeStream(of: Data.self, throwing: (any Error).self)
        output.onTermination = { _ in shutdown(connection, Int32(SHUT_RDWR)) }
        let started = reader
        Thread.detachNewThread {
            var reader = started
            while let size = reader.line().flatMap({ Int($0, radix: 16) }), size > 0, let chunk = reader.bytes(size) {
                output.yield(chunk)
                _ = reader.line()
            }
            output.finish()
            close(connection)
        }
        return HTTPResponse(status: status, headers: [:], body: body)
    }

    private struct Reader: Sendable {
        let connection: Int32
        private var received = Data()

        init(connection: Int32) { self.connection = connection }

        mutating func line() -> String? {
            while true {
                if let end = received.firstIndex(of: 0x0A) {
                    defer { received = Data(received[(end + 1)...]) }
                    return String(decoding: received[..<end], as: UTF8.self).trimmingCharacters(in: .newlines)
                }
                guard more() else { return nil }
            }
        }

        mutating func bytes(_ count: Int) -> Data? {
            while received.count < count { guard more() else { return nil } }
            defer { received = Data(received.dropFirst(count)) }
            return Data(received.prefix(count))
        }

        private mutating func more() -> Bool {
            var buffer = [UInt8](repeating: 0, count: 65_536)
            let count = recv(connection, &buffer, buffer.count, 0)
            if count > 0 { received.append(contentsOf: buffer[..<count]) }
            return count > 0
        }
    }
}
