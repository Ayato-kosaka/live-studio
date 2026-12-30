import Foundation
import LiveCore
import LiveCoreTesting
import LiveStream
import LiveStreamTesting
import Synchronization
import Testing
@testable import LiveApp

/// 本物の時計を、`speed` 倍に早めたもの。ずらすこともできる。
private final class FastClock: LiveClock {
    private let base = SystemLiveClock()
    private let speed: Int64
    private let extra = Mutex<Int64>(0)

    init(speed: Int64 = 1) { self.speed = speed }

    func skip(_ ms: Int64) { extra.withLock { $0 += ms } }
    func monotonicMs() -> Int64 { base.monotonicMs() * speed + extra.withLock { $0 } }
    func epochMs() -> Int64 { base.epochMs() }
    func sleep(ms: Int64) async throws { try await base.sleep(ms: max(ms / speed, 1)) }
}

/// 操作される側1台。
private final class HostSide: Sendable {
    let host: CompanionHost
    let port: Int
    let commands = Mutex<[CompanionCommand]>([])
    let remotes = Mutex<[String]>([])
    let codeGone = Mutex<[Bool]>([])

    init(clock: any LiveClock = SystemLiveClock()) async throws {
        final class Holder: Sendable { let side = Mutex<HostSide?>(nil) }
        let holder = Holder()
        host = CompanionHost(clock: clock, server: PosixByteListener(), ciphers: TestCiphers(), events: .init(
            onCommand: { command in holder.side.withLock { $0 }?.commands.withLock { $0.append(command) } },
            onRemotes: { names in holder.side.withLock { $0 }?.remotes.withLock { $0 = names } },
            onCodeGone: { used in holder.side.withLock { $0 }?.codeGone.withLock { $0.append(used) } }
        ))
        port = try await host.start(ports: [0])
        holder.side.withLock { $0 = self }
    }

    func connect(_ credential: CompanionCredential, name: String = "手元の端末", clock: any LiveClock = SystemLiveClock()) -> RemoteSide {
        RemoteSide(port, credential, name, clock)
    }

    func code() async -> CompanionCredential { .code(await host.newCode().code) }
}

private final class RemoteSide: Sendable {
    let client: CompanionClient
    let ticket = Mutex<CompanionTicket?>(nil)
    let statuses = Mutex<[CompanionStatus]>([])
    let end = Mutex<CompanionEnd?>(nil)

    init(_ port: Int, _ credential: CompanionCredential, _ name: String, _ clock: any LiveClock) {
        client = CompanionClient(PosixChannel.Factory().make(host: "127.0.0.1", port: port, secure: false), credential: credential, name: name, clock: clock, ciphers: TestCiphers())
        Task { [self] in
            let ended = await client.run(
                onTicket: { ticket in self.ticket.withLock { $0 = ticket } }, onStatus: { status in statuses.withLock { $0.append(status) } }
            )
            end.withLock { $0 = ended }
        }
    }
}

private func until(_ what: Comment, _ condition: () -> Bool, at location: SourceLocation = #_sourceLocation) async {
    for _ in 0..<1_000 {
        if condition() { return }
        try? await Task.sleep(for: .milliseconds(10))
    }
    Issue.record(what, sourceLocation: location)
}

struct CompanionTests {
    private struct Sample: Decodable {
        struct Message: Decodable {
            let plain: String
            let sealed: Data
        }

        let code: String
        let salt, hostNonce, remoteNonce, secret, remoteProof, hostProof, remoteKey, hostKey: Data
        let iterations: Int
        let fromRemote: [Message]
    }

    /// Android と同じ鍵・証明・暗号文になる。
    @Test func theKeysMatchTheSharedSample() throws {
        let sample = try JSONDecoder().decode(Sample.self, from: Data(contentsOf: TestData.root.appendingPathComponent("companion/handshake.json")))
        #expect(sample.iterations == CompanionCrypto.iterations)
        let keys = CompanionKeys(secret: sample.secret, hostNonce: sample.hostNonce, remoteNonce: sample.remoteNonce, TestCiphers())
        #expect(keys.remoteProof == sample.remoteProof)
        #expect(keys.hostProof == sample.hostProof)
        #expect(keys.remoteKey == sample.remoteKey)
        #expect(keys.hostKey == sample.hostKey)
        var (sealing, opening) = (CompanionCipher(key: keys.remoteKey, TestCiphers()), CompanionCipher(key: keys.remoteKey, TestCiphers()))
        for message in sample.fromRemote {
            #expect(try sealing.seal(Data(message.plain.utf8)) == message.sealed)
            #expect(try opening.open(message.sealed) == Data(message.plain.utf8))
        }
        // 順番が違えば開けない。
        #expect(throws: (any Error).self) { try opening.open(sample.fromRemote[0].sealed) }
    }

    /// 約束の文書に書いた欄の名前と、省き方。
    @Test func theHandshakeIsWrittenAsAgreed() throws {
        func fields(_ value: some Encodable) throws -> Set<String> {
            Set((try JSONSerialization.jsonObject(with: LiveCasterJSON.encode(value)) as? [String: Any] ?? [:]).keys)
        }
        #expect(try fields(CompanionHello(salt: Data(), nonce: Data(), iterations: 1)) == ["v", "salt", "nonce", "iterations"])
        #expect(try fields(CompanionJoin(nonce: Data(), proof: Data(), name: "名前")) == ["v", "nonce", "proof", "name"])
        #expect(try fields(CompanionAnswer(ok: true, proof: Data())) == ["ok", "proof"])
        #expect(try fields(CompanionAnswer(ok: false, reason: .full)) == ["ok", "reason"])
        #expect(try fields(CompanionMessage.ticket(CompanionTicket(id: "a", secret: Data()))) == ["type", "id", "secret"])
        #expect(try fields(CompanionMessage.status(CompanionStatus(live: true))) == ["type", "status"])
    }

    @Test func theCodeOpensAChannelBothWays() async throws {
        let side = try await HostSide()
        defer { side.host.close() }
        var status = CompanionStatus(live: true)
        status.viewers = 12
        side.host.publish(status)
        let remote = side.connect(await side.code())
        // つながる前に出ていた様子も届く。
        await until("様子が届かない") { remote.statuses.withLock { $0.last?.viewers } == 12 }
        #expect(side.remotes.withLock { $0 } == ["手元の端末"])
        #expect(side.codeGone.withLock { $0 } == [true])
        #expect(remote.client.send(.micMuted(muted: true)))
        #expect(remote.client.send(.zoom(zoom: 2)))
        await until("頼みが届かない") { side.commands.withLock { $0 } == [.micMuted(muted: true), .zoom(zoom: 2)] }
        for viewers in 13...40 {
            status.viewers = Int64(viewers)
            side.host.publish(status)
        }
        await until("いちばん新しい様子が届かない") { remote.statuses.withLock { $0.last?.viewers } == 40 }
        remote.client.close()
        await until("減らない") { side.remotes.withLock { $0.isEmpty } }
        #expect(!remote.client.send(.endLive))
    }

    @Test func aCodeWorksOnceAndNotAfterItExpires() async throws {
        let clock = FastClock()
        let side = try await HostSide(clock: clock)
        defer { side.host.close() }
        let code = await side.code()
        let first = side.connect(code)
        await until("つながらない") { first.ticket.withLock { $0 != nil } }
        let second = side.connect(code)
        await until("断られない") { second.end.withLock { $0 } == .refused(.code) }
        first.client.close()

        let old = await side.code()
        clock.skip(CompanionHost.codeLifeMs)
        let late = side.connect(old)
        await until("期限が切れても使える") { late.end.withLock { $0 } == .refused(.code) }
        #expect(late.statuses.withLock { $0.isEmpty })
    }

    @Test func tooManyWrongCodesKillTheRightOne() async throws {
        let side = try await HostSide()
        defer { side.host.close() }
        let right = await side.code()
        for _ in 0..<CompanionHost.maxWrong {
            let wrong = side.connect(.code("ZZZZZZZZ"))
            await until("断られない") { wrong.end.withLock { $0 } == .refused(.code) }
        }
        #expect(side.codeGone.withLock { $0 } == [false])
        let late = side.connect(right)
        await until("まだ使える") { late.end.withLock { $0 } == .refused(.code) }
    }

    @Test func aTicketReconnectsUntilTheHostSaysStop() async throws {
        let side = try await HostSide()
        defer { side.host.close() }
        let first = side.connect(await side.code())
        await until("札が来ない") { first.ticket.withLock { $0 != nil } }
        let ticket = try #require(first.ticket.withLock { $0 })
        #expect("\(ticket)" == "CompanionTicket")
        first.client.close()
        let second = side.connect(.ticket(ticket))
        await until("つなぎ直せない") { side.remotes.withLock { $0.count } == 1 && second.client.send(.unpinComment) }
        #expect(second.ticket.withLock { $0 } == nil)
        side.host.disconnectAll()
        await until("切れない") { second.end.withLock { $0 } == .lost }
        let third = side.connect(.ticket(ticket))
        await until("札がまだ使える") { third.end.withLock { $0 } == .refused(.ticket) }
    }

    @Test func aFourthRemoteIsRefusedAndTheOthersStay() async throws {
        let side = try await HostSide()
        defer { side.host.close() }
        var remotes: [RemoteSide] = []
        for number in 1...CompanionHost.maxRemotes {
            remotes.append(side.connect(await side.code(), name: "端末\(number)"))
            await until("つながらない") { side.remotes.withLock { $0.count } == number }
        }
        let extra = side.connect(await side.code())
        await until("断られない") { extra.end.withLock { $0 } == .refused(.full) }
        // いっぱいで断られても、合言葉は使い終わらない。
        #expect(side.codeGone.withLock { $0.count } == CompanionHost.maxRemotes)
        #expect(side.remotes.withLock { $0 } == ["端末1", "端末2", "端末3"])
        #expect(remotes.allSatisfy { $0.end.withLock { $0 } == nil })
    }

    /// 合言葉を知らない相手には、乱数のほかに何も渡さない。名乗らずに居座る相手は切る。
    @Test func strangersGetNothingAndAreCutOff() async throws {
        let side = try await HostSide(clock: FastClock(speed: 20))
        defer { side.host.close() }
        side.host.publish(CompanionStatus(live: true))
        for junk in [Data("GET / HTTP/1.1\r\n\r\n".utf8), Data([0, 0, 0, 2]) + Data("{}".utf8), Data()] {
            let channel = PosixChannel.Factory().make(host: "127.0.0.1", port: side.port, secure: false)
            try await channel.open()
            channel.write(junk) { _ in }
            var received = Data()
            while let more = try? await channel.read() { received += more }
            #expect(!String(decoding: received, as: UTF8.self).contains("status"))
            channel.abort()
        }
        #expect(side.remotes.withLock { $0.isEmpty })
        // そのあとも、ふつうにつながる。
        let remote = side.connect(await side.code())
        await until("つながらない") { remote.ticket.withLock { $0 != nil } }
    }

    /// 合言葉を知らない端末が待ち受けていたら、つながない。
    @Test func anImpostorIsNoticed() async throws {
        let server = PosixByteListener()
        defer { server.close() }
        let port = try await server.start(port: 0) { channel in
            _ = Task {
                try await channel.open()
                let wire = CompanionWire(channel)
                try await wire.writeJSON(CompanionHello(salt: CompanionCrypto.random(16), nonce: CompanionCrypto.random(16), iterations: CompanionCrypto.iterations))
                _ = try await wire.readJSON(CompanionJoin.self)
                try await wire.writeJSON(CompanionAnswer(ok: true, proof: CompanionCrypto.random(32)))
            }
        }
        let remote = RemoteSide(port, .code("K7PMX4RT"), "端末", SystemLiveClock())
        await until("気づかない") { remote.end.withLock { $0 } == .impostor }
    }

    /// 計算の回数を減らして合言葉を当てようとする相手には、証明を見せない。
    @Test func fewIterationsGetNoProof() async throws {
        let server = PosixByteListener()
        defer { server.close() }
        let leaked = Mutex(false)
        let port = try await server.start(port: 0) { channel in
            _ = Task {
                try await channel.open()
                let wire = CompanionWire(channel)
                try await wire.writeJSON(CompanionHello(salt: CompanionCrypto.random(16), nonce: CompanionCrypto.random(16), iterations: 1))
                if (try? await wire.readJSON(CompanionJoin.self)) != nil { leaked.withLock { $0 = true } }
            }
        }
        let remote = RemoteSide(port, .code("K7PMX4RT"), "端末", SystemLiveClock())
        await until("切らない") { remote.end.withLock { $0 } == .lost }
        #expect(!leaked.withLock { $0 })
    }

    /// 電波が切れると、相手からの知らせは来ない。黙ったままの相手は、こちらから切る。
    @Test func silenceIsTreatedAsLost() async throws {
        let server = PosixByteListener()
        defer { server.close() }
        let port = try await server.start(port: 0) { channel in
            _ = Task {
                try await channel.open()
                let wire = CompanionWire(channel)
                let nonce = CompanionCrypto.random(16)
                try await wire.writeJSON(CompanionHello(salt: Data(), nonce: nonce, iterations: CompanionCrypto.iterations))
                let join = try await wire.readJSON(CompanionJoin.self)
                let secret = TestCiphers().stretch("K7PMX4RT", salt: Data(), iterations: CompanionCrypto.iterations)
                try await wire.writeJSON(CompanionAnswer(ok: true, proof: CompanionKeys(secret: secret, hostNonce: nonce, remoteNonce: join.nonce, TestCiphers()).hostProof))
                // 読むだけで、何も返さない。
                while true { _ = try await wire.read() }
            }
        }
        let remote = RemoteSide(port, .code("K7PMX4RT"), "端末", FastClock(speed: 20))
        await until("つながらない") { remote.client.send(.unpinComment) }
        await until("切れたと分からない") { remote.end.withLock { $0 } == .lost }
    }

    @Test func readsWhatPeopleType() {
        #expect(CompanionInput.code(" k7pm-x4rt ") == "K7PMX4RT")
        for bad in ["", "K7PMX4R", "K7PMX4RT2", "K7PMX4R0", "K7PMX4RI"] { #expect(CompanionInput.code(bad) == nil) }
        #expect(CompanionInput.address("192.168.1.20")! == ("192.168.1.20", 47_800))
        #expect(CompanionInput.address(" 192.168.1.20:47801 ")! == ("192.168.1.20", 47_801))
        for bad in ["", "192.168.1", "192.168.1.256", "192.168.1.20:", "192.168.1.20:0", "192.168.1.20:70000", "example.com", "192.168.1.20:1:2", "1.2.3.-4"] {
            #expect(CompanionInput.address(bad) == nil, "\(bad)")
        }
        #expect((0..<50).allSatisfy { _ in let code = CompanionCrypto.newCode(); return CompanionInput.code(code) == code })
    }
}

@MainActor
struct CompanionScreenTests {
    /// 1台の配信を、もう1台から操作する。
    @Test func onePhoneControlsAnother() async throws {
        let (live, hand) = (await ModelApp(companion: true), await ModelApp(companion: true))
        let (desk, remote) = (try #require(live.model.desk), try #require(hand.model.companionRemote))
        desk.turn(true)
        await live.until("合言葉が出ない") { desk.state.code != nil && desk.state.address != nil }
        let address = try #require(desk.state.address.flatMap(CompanionInput.address))
        remote.connect(host: address.host, port: address.port, code: try #require(desk.state.code).code)
        await hand.until("つながらない") { remote.state.phase == .connected }
        #expect(desk.state.code == nil)
        #expect(desk.state.remotes == ["iPhone"])
        #expect(remote.state.status?.live == false)

        #expect(await live.model.saveStreamKey("abcd-efgh-1234"))
        live.model.messageShown(try #require(live.model.message))
        live.model.openPreview()
        #expect(live.model.start())
        await hand.until("配信中にならない") { remote.state.status?.live == true }
        remote.send(.micMuted(muted: true))
        await hand.until("消音にならない") { remote.state.status?.micMuted == true }
        remote.send(.cameraOff(off: true))
        await hand.until("カメラが止まらない") { remote.state.status?.cameraOff == true }
        #expect(live.model.status.camera.off)
        // 使えない頼みは、何も変えず、知らせも出さない。
        remote.send(.switchScene(sceneId: "無い場面"))
        remote.send(.zoom(zoom: .infinity))
        remote.send(.bgmVolume(volume: 0.5))
        remote.send(.endLive)
        await hand.until("終わらない") { remote.state.status?.live == false }
        #expect(live.model.message == nil)

        desk.disconnectAll()
        await hand.until("切れたと分からない") { remote.state.problem == .ended }
        desk.turn(false)
        #expect(desk.state == CompanionDeskState())
        await live.end()
        await hand.end()
    }

    /// 裏に回っているあいだはつながず、戻ったら合言葉なしでつなぎ直す。
    @Test func comesBackWithoutTypingAgain() async throws {
        let (live, hand) = (await ModelApp(companion: true), await ModelApp(companion: true))
        let (desk, remote) = (try #require(live.model.desk), try #require(hand.model.companionRemote))
        desk.turn(true)
        await live.until("合言葉が出ない") { desk.state.code != nil && desk.state.address != nil }
        let address = try #require(desk.state.address.flatMap(CompanionInput.address))
        remote.connect(host: address.host, port: address.port, code: try #require(desk.state.code).code)
        await hand.until("つながらない") { remote.state.phase == .connected }
        hand.model.onVisible(false, camera: false)
        await hand.until("切れない") { remote.state.phase == .reconnecting }
        #expect(remote.state.status != nil)
        hand.model.onVisible(true, camera: false)
        await hand.until("戻らない") { remote.state.phase == .connected }
        remote.disconnect()
        #expect(remote.state == CompanionRemoteState())
        await live.until("名前が残る") { desk.state.remotes.isEmpty }
        desk.turn(false)
        await live.end()
        await hand.end()
    }

    /// 配信キーと、貼り付けの URL と、コメントの中身は渡さない。
    @Test func theStatusHasNoSecrets() async throws {
        let app = await ModelApp(companion: true)
        #expect(await app.model.saveStreamKey("abcd-efgh-1234"))
        app.model.changeScenes { all in
            all.changingActive { scene in
                var next = scene
                next.layers.append(NewLayers.widget("https://alerts.example/himitsu", scene.orientation))
                return next
            }
        }
        await app.until("置けない") { app.model.companionStatus.layers.count == 1 }
        let text = String(decoding: try LiveCasterJSON.encode(app.model.companionStatus), as: UTF8.self)
        #expect(!text.contains("himitsu"))
        #expect(!text.contains("abcd"))
        // 全面のカメラを消させない。
        #expect(!app.model.companionStatus.layers.contains { $0.name == "カメラ" })
        await app.end()
    }
}
