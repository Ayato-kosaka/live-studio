import Foundation
import LiveCore
import LiveStream
import Observation

/// リモコンが使う、同じ回線のこと。アプリでは Network.framework、試験では POSIX のソケット。
public struct CompanionNetwork: Sendable {
    public var listener: @Sendable () -> any ByteListener
    public var channels: any ByteChannelFactory
    public var ciphers: any CompanionCiphers
    /// この端末が Wi-Fi・有線・テザリングで持つアドレス。無ければ nil。
    public var address: @Sendable () -> String?

    public init(
        listener: @escaping @Sendable () -> any ByteListener, channels: any ByteChannelFactory, ciphers: any CompanionCiphers,
        address: @escaping @Sendable () -> String?
    ) {
        self.listener = listener
        self.channels = channels
        self.ciphers = ciphers
        self.address = address
    }
}

public struct CompanionDeskState: Equatable, Sendable {
    /// 利用者が入れているか。アプリを開き直すと切れている。
    public var on = false
    /// リモコンの側で打ち込むアドレス。同じ回線につながっていなければ nil。
    public var address: String?
    /// 使い終わる・期限が来ると nil。
    public var code: CompanionCode?
    /// 間違いが続いて、合言葉を無効にした。
    public var blocked = false
    public var remotes: [String] = []
}

/// リモコン（F-19）で操作される側。入れてあるあいだだけ待ち受ける。
/// つながりが切れても・待ち受けられなくても、配信は変わらない。
@MainActor
@Observable
public final class CompanionDesk {
    private static let tickMs: Int64 = 1_000
    private static let retryMs: Int64 = 5_000
    /// 続けて変わるときは、1秒に5回まで。
    private static let publishMs: Int64 = 200

    public private(set) var state = CompanionDeskState()

    @ObservationIgnored private let network: CompanionNetwork
    @ObservationIgnored private let clock: any LiveClock
    @ObservationIgnored private let ports: [Int]
    @ObservationIgnored private let status: @MainActor () -> CompanionStatus
    @ObservationIgnored private let apply: @MainActor (CompanionCommand) -> Void
    @ObservationIgnored private var host: CompanionHost?
    @ObservationIgnored private var serving: Task<Void, Never>?
    @ObservationIgnored private var publishing: Task<Void, Never>?

    init(
        _ network: CompanionNetwork, clock: any LiveClock, ports: [Int] = CompanionHost.defaultPorts,
        status: @escaping @MainActor () -> CompanionStatus, apply: @escaping @MainActor (CompanionCommand) -> Void
    ) {
        self.network = network
        self.clock = clock
        self.ports = ports
        self.status = status
        self.apply = apply
    }

    public func turn(_ on: Bool) {
        guard on != state.on else { return }
        state = CompanionDeskState(on: on)
        if on {
            serving = Task { await serve() }
        } else {
            serving?.cancel()
            serving = nil
            leave()
        }
    }

    /// もう1台つなぐ・期限が切れたときに、合言葉を出し直す。
    public func renewCode() {
        guard let host else { return }
        Task { await renew(host) }
    }

    public func disconnectAll() { host?.disconnectAll() }

    private func leave() {
        publishing?.cancel()
        publishing = nil
        host?.close()
        host = nil
    }

    private func renew(_ from: CompanionHost) async {
        let code = await from.newCode()
        guard host === from else { return }
        state.code = code
        state.blocked = false
    }

    private func serve() async {
        while !Task.isCancelled {
            let (events, sender) = AsyncStream.makeStream(of: Event.self)
            let opened = CompanionHost(clock: clock, server: network.listener(), ciphers: network.ciphers, events: CompanionHost.Events(
                onCommand: { sender.yield(.command($0)) }, onRemotes: { sender.yield(.remotes($0)) }, onCodeGone: { sender.yield(.codeGone(used: $0)) }
            ))
            // 届いた順に1つずつ行う。
            let hearing = Task { [weak self] in for await event in events { self?.hear(event, from: opened) } }
            defer {
                sender.finish()
                hearing.cancel()
                opened.close()
            }
            if let port = try? await opened.start(ports: ports), !Task.isCancelled {
                host = opened
                let stopped = Task { await opened.waitUntilStopped() }
                let showing = Task { await show(port) }
                await renew(opened)
                await withTaskCancellationHandler { await stopped.value } onCancel: { opened.close() }
                showing.cancel()
                guard !Task.isCancelled else { return }
                leave()
                state = CompanionDeskState(on: true)
            }
            // 許可がまだ無い・回線が変わった。間を空けて開き直す。
            guard (try? await clock.sleep(ms: Self.retryMs)) != nil else { return }
        }
    }

    /// アドレスと、合言葉の期限。
    private func show(_ port: Int) async {
        repeat {
            let address = network.address().map { port == CompanionHost.defaultPorts[0] ? $0 : "\($0):\(port)" }
            if address != state.address { state.address = address }
            if let code = state.code, code.expiresAtMs <= clock.monotonicMs() { state.code = nil }
        } while (try? await clock.sleep(ms: Self.tickMs)) != nil
    }

    private enum Event: Sendable {
        case command(CompanionCommand)
        case remotes([String])
        case codeGone(used: Bool)
    }

    private func hear(_ event: Event, from: CompanionHost) {
        guard host === from else { return }
        switch event {
        case .command(let command): apply(command)
        case .remotes(let names):
            state.remotes = names
            if names.isEmpty {
                publishing?.cancel()
                publishing = nil
            } else if publishing == nil {
                publishing = Task { [weak self] in await self?.publish(from) }
            }
        case .codeGone(let used):
            state.code = nil
            state.blocked = !used
        }
    }

    /// つながっているあいだだけ、変わったときと1秒ごとに送る。
    private func publish(_ host: CompanionHost) async {
        var sent: CompanionStatus?
        var sentAtMs: Int64 = 0
        repeat {
            let now = status()
            var same = now
            same.elapsedMs = sent?.elapsedMs ?? 0
            guard same != sent || clock.monotonicMs() - sentAtMs >= Self.tickMs else { continue }
            host.publish(now)
            sent = now
            sentAtMs = clock.monotonicMs()
        } while (try? await clock.sleep(ms: Self.publishMs)) != nil
    }
}
