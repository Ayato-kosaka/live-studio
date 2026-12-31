import Foundation
import LiveCore
import LiveMediaCore
import LiveStream

// 配信中の見張り。どれも `jobs` として動き、終えるときに全部止まってから片づけに入る。
extension LiveController {
    func run(_ live: LiveSession, _ broadcast: Broadcast?) {
        job { await $0.markConnection(live) }
        job { await $0.keepSending(live) }
        job { await $0.watchEngine(live) }
        job { await $0.everySecond(live) }
        let changes = device.networkChanges()
        job { _ in for await _ in changes { live.publisher.onNetworkChanged() } }
        let engine = parts.engine
        jobs.append(follow([device.state.changes, engine.stats.changes], {
            [$0.device.state.value.thermal, engine.stats.value.cameraStatus]
        }, skipsFirst: true) { me, _ in me.measureHeat() })
        jobs.append(follow([scenes.collection.changes], { $0.scenes.value.activeSceneId }, skipsFirst: true) { me, _ in
            me.mark(.sceneChanged)
            // 場面を選び直したら、オープニングを待たずに移る。
            me.skipOpening()
        })
        if let chat = parts.chat {
            let alerts = alerts, spam = spam
            job { me in await alerts.run { await me.alerted($0, rings: $1) } }
            spam.clear()
            jobs.append(follow([chat.hidden.changes], { _ in Set(chat.hidden.value.map(\.channelId)) }) { _, ids in spam.hide(ids) })
            let watched = chat.batches(subscriber: "spam")
            job { _ in for await batch in watched { spam.accept(batch) } }
            let arriving = chat.batches(subscriber: "records")
            job { me in for await batch in arriving { await me.receive(batch.events) } }
            alertUnfinished()
            jobs.append(follow([chat.state.changes], { _ in chat.state.value.connection }) { me, connection in
                if connection == .quotaExhausted || connection == .authRequired { me.mark(.chatStopped, connection.rawValue) }
            })
            job { await $0.watchStalledChat(chat) }
        }
        job { await $0.keepRecords() }
        guard let api = live.api, let broadcast else { return }
        job { await $0.keepBroadcastLive(api, broadcast.id) }
        job { await $0.watchViewers(api, broadcast.id) }
        if remote.value.isOn(.ads) { job { await $0.readAds(broadcast.id) } }
    }

    func mark(_ kind: MarkKind, _ detail: String = "") {
        guard let live = session else { return }
        let mark = SessionMark(atMs: parts.clock.monotonicMs() - live.startedAtMs, kind: kind, detail: detail)
        live.log.mark(mark)
        notes?.book.mark(mark)
        touchRecords()
    }

    /// 熱と電池に効く機能の入切と、新しく起きた不調を記録する。毎秒呼ぶので、1秒より短い入切は残らない。
    private func markChanges() {
        guard let before = notes else { return }
        let (features, problems) = (featuresInUse(), parts.engine.problems.value.active)
        for feature in features.subtracting(before.features) { mark(.featureOn, feature.rawValue) }
        for feature in before.features.subtracting(features) { mark(.featureOff, feature.rawValue) }
        for problem in problems.subtracting(before.problems) { mark(.error, problem.rawValue) }
        notes?.features = features
        notes?.problems = problems
    }

    /// 熱と電池に効く機能のうち、いま動かしているもの。
    private func featuresInUse() -> Set<Feature> {
        let status = status.value
        let audio = wantedAudio()
        var used = shownScene()?.featuresInUse ?? []
        if !usedEffects().isNeutral { used.insert(.beauty) }
        if audio.bgm != nil { used.insert(.bgm) }
        if audio.noiseReduction { used.insert(.noiseReduction) }
        if audio.inputId != nil { used.insert(.externalMic) }
        if status.camera != status.camera.resettingManual() { used.insert(.manualCamera) }
        if status.isRecording { used.insert(.recording) }
        if status.delayMs > 0 { used.insert(.streamDelay) }
        if preparedFor?.codec == .hevc { used.insert(.hevc) }
        if let quality = status.quality, quality.fps > 30 || quality.resolution > .p1080 { used.insert(.highQuality) }
        return used
    }

    /// 1回のやり直しはすぐ直ることが多いので、続いたときだけ知らせる。
    private func watchStalledChat(_ chat: any ChatHub) async {
        let state = chat.state
        while !Task.isCancelled {
            guard (try? await state.first { $0.connection == .retrying }) != nil else { return }
            let recovered = try? await withTimeout(ms: Timing.chatStalledMs, clock: parts.clock) { try await state.first { $0.connection != .retrying } }
            if Task.isCancelled { return }
            if recovered != nil { continue }
            update { $0.chatStalled = true }
            guard (try? await state.first { $0.connection != .retrying }) != nil else { return }
            update { $0.chatStalled = false }
        }
    }

    private func markConnection(_ live: LiveSession) async {
        var lost = false
        for await state in live.publisher.state.values() {
            switch state {
            case .reconnecting(_, _, _, let cause), .failed(let cause):
                if !lost { mark(.disconnected, cause.rawValue) }
                lost = true
            case .live:
                notes?.connected = true
                if lost { mark(.reconnected) }
                lost = false
            case .idle, .connecting, .delayed: continue
            }
        }
    }

    /// 利用者が終えるまで配信をやめない（F-01）。前の接続が相手側に残っていて断られることもある。
    ///
    /// 状態は変わったときしか届かない。待っているあいだに「失敗 → 接続中 → 同じ失敗」と進むと何も届かないので、
    /// 届いた値で動かず、毎回いまの状態を見る。
    private func keepSending(_ live: LiveSession) async {
        var wait = Timing.restartDelayMs
        var startedAtMs = parts.clock.monotonicMs()
        while !Task.isCancelled {
            guard (try? await live.publisher.state.first(where: \.isFailed)) != nil else { return }
            // 断られ続けているあいだは間を延ばす。しばらく送れていたあとと、回線が替わったときは、すぐやり直す。
            if parts.clock.monotonicMs() - startedAtMs >= Timing.steadyMs { wait = Timing.restartDelayMs }
            let changes = device.networkChanges()
            _ = try? await withTimeout(ms: wait, clock: parts.clock) { await changes.first { true } }
            if Task.isCancelled { return }
            wait = min(wait * 2, Timing.maxResendDelayMs)
            startedAtMs = parts.clock.monotonicMs()
            await live.sending.withLock {
                if !Task.isCancelled, live.publisher.state.value.isFailed { try? live.publisher.start(live.target) }
            }
        }
    }

    /// カメラや符号化器が続けられなくなったら、同じ送り先のまま作り直す。動き出してすぐまた失敗しても、続ける。
    private func watchEngine(_ live: LiveSession) async {
        let engine = parts.engine
        var wait = Timing.restartDelayMs
        while !Task.isCancelled {
            guard case .failed(let cause)? = try? await engine.state.first(where: \.isFailed) else { return }
            mark(.error, cause.rawValue)
            await engine.release()
            if Task.isCancelled { return }
            guard let config = rebuiltConfig() else { return }
            await engine.prepare(config)
            if engine.state.value == .ready, !Task.isCancelled {
                await live.sending.withLock {
                    if Task.isCancelled { return }
                    // 映像の時刻が 0 に戻るので、送信も始め直す。
                    await live.publisher.stop()
                    try? await engine.start()
                    if !Task.isCancelled, engine.state.value.isRunning { try? live.publisher.start(live.target) }
                }
                if Task.isCancelled { return }
                if notes?.wantsRecording == true, engine.state.value.isRunning { startRecording() }
                // しばらく続けて動いたら、次に失敗したときはすぐ作り直す。
                _ = try? await withTimeout(ms: Timing.steadyMs, clock: parts.clock) { try await engine.state.first(where: \.isFailed) }
                if !engine.state.value.isFailed {
                    wait = Timing.restartDelayMs
                    continue
                }
            }
            guard (try? await parts.clock.sleep(ms: wait)) != nil else { return }
            wait = min(wait * 2, Timing.maxRestartDelayMs)
        }
    }

    private func rebuiltConfig() -> EngineConfig? {
        guard let config = preparedFor, let quality = notes?.quality.state else { return nil }
        return try? EngineConfig(
            orientation: config.orientation, quality: quality, keyFrameIntervalSec: config.keyFrameIntervalSec,
            audioBitrateKbps: config.audioBitrateKbps, codec: config.codec, animatedImages: config.animatedImages
        )
    }

    private func everySecond(_ live: LiveSession) async {
        var count = 0
        while !Task.isCancelled {
            if count % Timing.heatEverySec == 0 { measureHeat() }
            if count % Timing.loadEverySec == 0 { notes?.load = device.processLoad() }
            let now = parts.clock.monotonicMs()
            var network = live.publisher.stats.value.network
            network.atMs = now
            network.connected = network.connected && live.publisher.state.value.isLive
            // 溜めているあいだ（F-30）は、つながらないのが当たり前。回線のせいにして画質を下げない。
            let buffering = notes?.connected == false && status.value.delayMs > 0
            if !buffering { control(.network(network)) }
            notes?.sceneSeconds[scenes.value.activeSceneId, default: 0] += 1
            notes?.effectSeconds[usedEffects(), default: 0] += 1
            markChanges()
            if !buffering, let sample = sample(live, now, network) {
                live.log.append(sample)
                notes?.book.minutes.add(sample)
            }
            // 締めた1分ぶんを書く。測れない分にも、動いていた印は残す。
            if count % 60 == 0 { touchRecords() }
            update { $0.sentKbps = network.sentKbps }
            count += 1
            guard (try? await parts.clock.sleep(ms: 1_000)) != nil else { return }
        }
    }

    private func measureHeat() {
        control(.thermal(ThermalInput(
            atMs: parts.clock.monotonicMs(), status: device.state.value.thermal, cameraStatus: parts.engine.stats.value.cameraStatus
        )))
    }

    private func control(_ input: ControlInput) {
        guard let before = notes?.quality.state, let after = notes?.quality.accept(input) else { return }
        notes?.outcome.accept(input, state: after, network: device.state.value.network)
        if after == before { return }
        parts.engine.applyQuality(after)
        mark(.qualityChanged, "\(after.thermalLevel.rawValue) \(after.resolution.shortSide)p\(after.fps) \(after.videoBitrateKbps)kbps")
        update { $0.quality = after }
    }

    private func sample(_ live: LiveSession, _ now: Int64, _ network: NetworkInput) -> MetricSample? {
        guard let notes else { return nil }
        let state = device.state.value
        let stats = parts.engine.stats.value
        let reading = parts.chat?.state.value
        return MetricSample(
            atMs: now - live.startedAtMs, quality: notes.quality.state, encodedFps: stats.encodedFps, sentKbps: network.sentKbps,
            queuedMs: network.queuedMs, droppedByEncoder: stats.droppedFrames,
            droppedByNetwork: live.publisher.stats.value.droppedVideoFrames, connected: network.connected, network: state.network,
            thermalStatus: [state.thermal, stats.cameraStatus].compactMap(\.self).max(), batteryPercent: state.batteryPercent,
            charging: state.charging, cpuPercent: notes.load?.cpuPercent, memoryMb: notes.load?.memoryMb,
            chatReceived: reading?.received ?? 0, chatLagMs: reading?.connection == .live ? parts.takeChatLagMs() : nil,
            viewers: status.value.viewers
        )
    }

    /// 映像が届けば自動で始まる設定で作るが、始まらないことがあるので、始まるまで見届ける。
    /// 始まったあとは、YouTube の側で終えられていないかをゆっくり見る。
    private func keepBroadcastLive(_ api: any LiveApi, _ id: String) async {
        while !Task.isCancelled {
            do {
                let now = try await api.broadcast(id: id)
                try Task.checkCancellation()
                update { $0.broadcast = now }
                if now.status == .complete || now.status == .revoked { return }
                if now.status == .live { notes?.reachedLive = true }
                if notes?.reachedLive == false, now.status != .liveStarting, let streamId = now.boundStreamId,
                   try await api.stream(id: streamId).status == .active {
                    let started = try await api.goLive(broadcastId: id)
                    try Task.checkCancellation()
                    update { $0.broadcast = started }
                    notes?.reachedLive = started.status == .live
                }
            } catch let error as LiveApiError {
                mark(.error, error.kind.rawValue)
                if error.kind == .quotaExceeded || error.kind == .unauthorized { return update { $0.apiProblem = true } }
            } catch {
                return
            }
            let wait = notes?.reachedLive == true ? Timing.broadcastCheckMs : Timing.goLivePollMs
            guard (try? await parts.clock.sleep(ms: wait)) != nil else { return }
        }
    }

    private func watchViewers(_ api: any LiveApi, _ id: String) async {
        // 割り当てが減ってきたら、コメントを読む分を残すために間を広げる。
        while (try? await parts.clock.sleep(ms: pacer.statisticsPeriodMs(remaining: parts.chat?.state.value.quotaRemaining ?? .max))) != nil {
            do {
                let now = if let studio = parts.studio {
                    try await studio.statistics(broadcastId: id)
                } else {
                    LiveStatistics(viewers: try await api.concurrentViewers(broadcastId: id), likes: nil)
                }
                notes?.insights.statistics(atEpochMs: parts.clock.epochMs(), viewers: now.viewers, likes: now.likes)
                notes?.book.statistics(atEpochMs: parts.clock.epochMs(), viewers: now.viewers, likes: now.likes)
                update {
                    $0.viewers = now.viewers
                    $0.likes = now.likes
                }
            } catch let error as LiveApiError where error.kind == .quotaExceeded {
                return
            } catch {}
        }
    }
}
