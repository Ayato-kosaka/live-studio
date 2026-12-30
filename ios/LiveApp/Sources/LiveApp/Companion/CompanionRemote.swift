import Foundation
import LiveCore
import LiveStream
import Observation

/// つながらなかった理由。画面が次の一手に直す。
public enum RemoteProblem: Sendable {
    case notFound, code, full, version, ended

    init(_ end: CompanionEnd) {
        self = switch end {
        case .lost: .notFound
        case .impostor, .refused(.code): .code
        case .refused(.ticket): .ended
        case .refused(.full): .full
        case .refused(.version): .version
        }
    }

    public var text: String {
        switch self {
        case .notFound: "見つかりません。同じ Wi-Fi か、アドレスが合っているかを確かめてください。"
        case .code: "合言葉が違うか、期限が切れています。新しい合言葉を出してください。"
        case .full: "つなげる台数がいっぱいです。"
        case .version: "アプリの版が合いません。両方の端末で新しくしてください。"
        case .ended: "配信する端末の側で切られました。"
        }
    }
}

public struct CompanionRemoteState: Equatable, Sendable {
    public enum Phase: Sendable { case off, connecting, connected, reconnecting }

    public var phase = Phase.off
    /// 最後に届いた様子。つなぎ直しているあいだも残す。
    public var status: CompanionStatus?
    public var problem: RemoteProblem?
}

/// この端末をリモコンにする側（F-19）。電波が切れたら、合言葉を打ち直さずにつなぎ直す。
@MainActor
@Observable
public final class CompanionRemote {
    private static let retryMs: Int64 = 2_000

    public private(set) var state = CompanionRemoteState()

    @ObservationIgnored private let network: CompanionNetwork
    @ObservationIgnored private let clock: any LiveClock
    @ObservationIgnored private let name: String
    /// このアプリの画面が見えているか。見えていないあいだは、つながない。
    @ObservationIgnored private let visible = StateSource(true)
    @ObservationIgnored private var job: Task<Void, Never>?
    @ObservationIgnored private var client: CompanionClient?

    init(_ network: CompanionNetwork, clock: any LiveClock, name: String) {
        self.network = network
        self.clock = clock
        self.name = name
    }

    /// `code` は `CompanionInput.code` でそろえたもの。
    public func connect(host: String, port: Int, code: String) {
        disconnect()
        state = CompanionRemoteState(phase: .connecting)
        job = Task { await keep(host, port, code) }
    }

    public func send(_ command: CompanionCommand) { client?.send(command) }

    public func disconnect() {
        job?.cancel()
        job = nil
        client?.close()
        client = nil
        state = CompanionRemoteState()
    }

    func setVisible(_ on: Bool) {
        visible.send(on)
        if !on { client?.close() }
    }

    private enum Event: Sendable {
        case ticket(CompanionTicket)
        case status(CompanionStatus)
        case end(CompanionEnd)
    }

    private func keep(_ host: String, _ port: Int, _ code: String) async {
        var ticket: CompanionTicket?
        while true {
            for await seen in visible.state.values() where seen { break }
            guard !Task.isCancelled else { return }
            let opened = CompanionClient(
                network.channels.make(host: host, port: port, secure: false), credential: ticket.map { .ticket($0) } ?? .code(code),
                name: name, clock: clock, ciphers: network.ciphers
            )
            client = opened
            let (events, sender) = AsyncStream.makeStream(of: Event.self)
            Task {
                let end = await opened.run(onTicket: { sender.yield(.ticket($0)) }, onStatus: { sender.yield(.status($0)) })
                sender.yield(.end(end))
                sender.finish()
            }
            var end = CompanionEnd.lost
            for await event in events {
                switch event {
                case .ticket(let received): ticket = received
                case .status(let status): if !Task.isCancelled { state = CompanionRemoteState(phase: .connected, status: status) }
                case .end(let reason): end = reason
                }
            }
            // やめた。次につないだ分の様子に触らない。
            guard !Task.isCancelled else { return }
            client = nil
            guard end == .lost, ticket != nil else {
                state = CompanionRemoteState(problem: RemoteProblem(end))
                return
            }
            state.phase = .reconnecting
            guard (try? await clock.sleep(ms: Self.retryMs)) != nil else { return }
        }
    }
}
