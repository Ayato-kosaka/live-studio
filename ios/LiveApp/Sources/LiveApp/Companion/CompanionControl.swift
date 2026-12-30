import LiveCore
import LiveMediaCore
import LiveStream

extension AppModel {
    /// リモコンからの頼みを、画面から押したときと同じ操作に直す。使えない頼みは黙って捨てる。
    func apply(_ command: CompanionCommand) {
        switch command {
        case .micMuted(let muted): order { await $0.setMuted(muted) }
        case .cameraOff(let off): setCameraOff(off)
        case .frontCamera(let front):
            // カメラの切り替えは絵が止まるので、映していないカメラには切り替えない。
            guard capabilities.cameras.contains(where: { $0.facing == (front ? .front : .back) }) else { return }
            order { await $0.setFacing(front ? .front : .back) }
        case .zoom(let zoom): setZoom(zoom)
        case .exposure(let ev):
            guard let camera = activeCamera, ev.isFinite else { return }
            adjustCamera { $0.exposureEv = min(max(ev, camera.minExposureEv), camera.maxExposureEv) }
        case .torch(let on): setTorch(on)
        case .switchScene(let id):
            changeScenesQuietly { all in
                // 向きの違う場面には、配信を止めずに替えられない。
                guard let wanted = all.scenes.first(where: { $0.id == id }), wanted.orientation == all.active?.orientation else { return all }
                var next = all
                next.activeSceneId = id
                return next
            }
        case .showLayer(let id, let visible):
            changeScenesQuietly { $0.changingActive { $0.changing(id) { $0.visible = visible } } }
        case .unpinComment: unpin()
        case .bgmVolume(let volume):
            guard volume.isFinite, settings.bgm != nil else { return }
            change { $0.bgm?.volume = min(max(volume, 0), 1) }
        case .react(let kind): react(kind)
        case .record(let on): if status.stage == .live, status.isRecording != on { setRecording(on) }
        case .endLive: if status.stage == .live { end(completeBroadcast: true) }
        }
    }

    /// 離れた端末からの頼みの失敗は、配信者の画面に出さない。
    private func changeScenesQuietly(_ change: @escaping @Sendable (SceneCollection) throws -> SceneCollection) {
        let scenes = services.scenes
        Task { await scenes.update(change) }
    }

    /// リモコンに見せる様子。配信キー・ウィジェットの URL・コメントの中身は入れない。
    var companionStatus: CompanionStatus {
        let (camera, scene) = (activeCamera, scenes.active)
        var seen = CompanionStatus(live: status.stage == .live)
        seen.elapsedMs = status.startedAtMs.map { max(0, nowMs - $0) } ?? 0
        seen.reconnecting = seen.live && !status.publish.isLive
        seen.micMuted = status.micMuted
        seen.cameraOff = status.camera.off
        seen.frontCamera = scene?.camera?.facing == .front
        seen.zoom = status.camera.zoom
        seen.minZoom = camera?.minZoom ?? 1
        seen.maxZoom = camera?.maxZoom ?? 1
        seen.exposureEv = status.camera.exposureEv
        seen.torch = status.camera.torch
        seen.recording = status.isRecording
        seen.bgmVolume = settings.bgm?.volume ?? 0
        seen.commentPinned = pinned != nil
        seen.activeSceneId = scenes.activeSceneId
        seen.scenes = scenes.scenes.filter { $0.orientation == scene?.orientation }.map { CompanionStatus.Item(id: $0.id, name: $0.name) }
        // 全面のカメラは貼り付けではない。消すと真っ黒になる。
        seen.layers = (scene?.layers ?? []).filter { layer in
            if case .camera = layer { layer.frame != .full } else { true }
        }.map { CompanionStatus.LayerItem(id: $0.id, name: $0.label, visible: $0.visible) }
        seen.thermalLevel = status.quality?.thermalLevel ?? .normal
        seen.batteryPercent = device.batteryPercent
        seen.sentKbps = status.sentKbps
        seen.fps = Int(services.parts.engine.stats.value.encodedFps.rounded())
        seen.viewers = status.viewers
        return seen
    }

    /// 別の端末からの操作を使える版か。
    public var canUseCompanion: Bool { services.companion != nil && isOn(.companion) }
}
