import Foundation
import LiveCore

/// 描くもの1つ。奥から順に並べる。
public struct DrawItem: Sendable {
    public var image: any MediaImage
    /// 四角の中の位置（左上が (0, 0)）→ 画面の位置（中央が (0, 0)、上が +1）。
    public var position: Affine
    /// 四角の中の位置 → 絵の中の位置（左上が (0, 0)）。
    public var uv: Affine
    public var opacity: Float
    /// カメラ・外の映像・動画。透けておらず、色の調整が効く。false なら、透明度を掛け終えた絵。
    public var isVideo: Bool
    public var beauty: BeautyPlan?
    /// 描く大きさ（画素）。角丸の計算と、美肌の下ごしらえの大きさに使う。
    public var width: Float
    public var height: Float
    /// 角の丸みの半径（画素）。0 なら計算ごと外す。
    public var cornerRadius: Float

    public init(
        image: any MediaImage, position: Affine, uv: Affine, opacity: Float, isVideo: Bool, beauty: BeautyPlan?, width: Float, height: Float,
        cornerRadius: Float
    ) {
        self.image = image
        self.position = position
        self.uv = uv
        self.opacity = opacity
        self.isVideo = isVideo
        self.beauty = beauty
        self.width = width
        self.height = height
        self.cornerRadius = cornerRadius
    }
}

/// 場面と、いま届いている絵から、描くものの並びを作る。毎コマ呼ぶ。`queue` の上だけで使う。
final class SceneComposer {
    /// いま届いている絵1枚。
    struct Source {
        var image: any MediaImage
        var shape: SourceShape
    }

    struct Input {
        var scene: Scene
        var overlay = OverlayContent()
        var effects = EffectSettings()
        /// 画面の側が描いて渡した絵。
        var pictures: [String: any MediaImage] = [:]
        var beautyCap = BeautyCap.full
        /// 熱で動きを止めているあいだは false。
        var allowsMotion = true
        /// 動く画像（GIF など）を動かす。
        var animatesImages = true
        var mainCamera: (facing: CameraFacing, source: Source)?
        var pipCamera: (facing: CameraFacing, source: Source)?
        /// 主のカメラの代わりに出す、待機の絵（カメラのオフ・戻る途中）。
        var standby: StandbyPicture?
        var feeds: [FeedSource: Source] = [:]
        var playlist: PlaylistStage.Shown = .nothing
        var nowMs: Int64
        var epochMs: Int64
    }

    /// 流す文字の速さ。1秒に、画面の幅のどれだけ動くか。
    private static let scrollPerSec: Float = 0.18

    private let design: DesignCanvas
    private let artworks: ArtworkStore
    private let animations: AnimationStore
    private let clock = ClockText()
    private var alerts = AlertTimeline()
    private var pins = PinTimeline()
    private var reactions = ReactionStage()
    private var fader = StrengthFader()

    init(_ design: DesignCanvas, _ artworks: ArtworkStore, _ animations: AnimationStore) {
        self.design = design
        self.artworks = artworks
        self.animations = animations
    }

    /// 重ねる中身が変わったとき。新しい通知なら、鳴らす音の貼り付けを返す。
    func note(_ overlay: OverlayContent, scene: Scene, allowsMotion: Bool, nowMs: Int64) -> Layer.Alert? {
        pins.update(overlay.pinnedComment, nowMs: nowMs)
        reactions.update(overlay.reaction, allowed: allowsMotion, nowMs: nowMs)
        guard alerts.update(overlay.alert, nowMs: nowMs), let event = overlay.alert else { return nil }
        return OverlayPlanner.alertLayer(scene, event)
    }

    func compose(_ input: Input, width: Int, height: Int) -> RenderJob {
        let strength = fader.next(BeautyPlan.targetStrength(input.effects.smoothing, cap: input.beautyCap), nowMs: input.nowMs)
        let beauty = BeautyPlan(strength: strength, cap: input.beautyCap)
        // 2台のときは、顔が映っている側（前のカメラ）だけに美肌をかける。
        let beautifiesPip = input.pipCamera?.facing == .front
        let canvas = Canvas(width: width, height: height, design: design)

        var items: [DrawItem] = []
        var drawn = Set<String>()
        var animated = Set<String>()
        for layer in input.scene.layers where layer.visible && layer.opacity > 0 {
            switch layer {
            case .camera(let l):
                if let camera = input.mainCamera {
                    items.append(canvas.video(camera.source, l.frame, l.opacity, mirrored: l.mirrored, beauty: beautifiesPip ? nil : beauty))
                } else if let standby = input.standby {
                    for part in Self.standbyParts(standby, l.frame, design) {
                        drawn.insert(part.id)
                        if let ready = artworks.request(part.id, part.artwork, allowStale: true) {
                            items.append(canvas.picture(ready, l.frame, l.opacity, fills: part.fills))
                        }
                    }
                }
            case .cameraPip(let l):
                if let camera = input.pipCamera {
                    items.append(canvas.video(
                        camera.source, l.frame, l.opacity, radius: l.cornerRadius, mirrored: l.mirrored, beauty: beautifiesPip ? beauty : nil
                    ))
                }
            case .feed(let l):
                if let source = input.feeds[l.source] {
                    let frame = l.fill ? l.frame : canvas.fitted(source.shape, l.frame)
                    items.append(canvas.video(source, frame, l.opacity, radius: l.cornerRadius))
                }
            case .playlist(let l):
                switch input.playlist {
                case .nothing: break
                case .video(let source): items.append(canvas.video(source, canvas.fitted(source.shape, l.frame), l.opacity))
                case .still(let assetId):
                    drawn.insert(l.id)
                    if let ready = artworks.request(l.id, .image(assetId: assetId), allowStale: true) {
                        items.append(canvas.picture(ready, l.frame, l.opacity))
                    }
                }
            case .widget, .qr, .comments, .drawing:
                if let image = input.pictures[layer.id] {
                    items.append(canvas.picture(.init(image: image, content: .full), layer.frame, layer.opacity))
                }
            case .image(let l):
                if input.allowsMotion, input.animatesImages {
                    animated.insert(l.id)
                    if let ready = animations.request(l.id, assetId: l.assetId, nowMs: input.nowMs) {
                        items.append(canvas.picture(ready, l.frame, l.opacity))
                        continue
                    }
                }
                if let item = overlay(layer, input, canvas, &drawn) { items.append(item) }
            case .text, .clock, .pinnedComment, .alert, .captions:
                if let item = overlay(layer, input, canvas, &drawn) { items.append(item) }
            }
        }
        // 感情の効果。いつもいちばん手前。
        for (kind, particles) in reactions.look(nowMs: input.nowMs) {
            let id = "reaction-\(kind.rawValue)"
            drawn.insert(id)
            guard let ready = artworks.request(id, .emoji(kind.emoji), allowStale: true) else { continue }
            for p in particles {
                let (w, h) = (p.size * Float(DesignCanvas.shortSide) / Float(design.width), p.size * Float(DesignCanvas.shortSide) / Float(design.height))
                let frame = Frame(x: p.x - w / 2, y: p.y - h / 2, width: w, height: h, rotationDeg: p.rotationDeg)
                items.append(canvas.picture(ready, frame, p.opacity))
            }
        }
        artworks.retain(drawn)
        animations.retain(animated)
        return RenderJob(items: items, color: ColorAdjust(input.effects), width: width, height: height)
    }

    /// 裏に回ったときに流す画。まだ描けていなければ nil で、`store` が描き始める。
    static func standbyJob(_ picture: StandbyPicture, design: DesignCanvas, store: ArtworkStore, width: Int, height: Int) -> RenderJob? {
        let canvas = Canvas(width: width, height: height, design: design)
        let parts = standbyParts(picture, .full, design)
        let items = parts.compactMap { part in
            store.request(part.id, part.artwork, allowStale: false).map { canvas.picture($0, .full, 1, fills: part.fills) }
        }
        // 読めない画像なら、暗い地だけを出す。
        guard parts.allSatisfy({ store.isPainted($0.id, $0.artwork) }) else { return nil }
        return RenderJob(items: items, color: nil, width: width, height: height)
    }

    private static func standbyParts(
        _ picture: StandbyPicture, _ frame: Frame, _ design: DesignCanvas
    ) -> [(id: String, artwork: Artwork, fills: Bool)] {
        let base = (id: "standby", artwork: Artwork.solid(color: "#FF14171C"), fills: true)
        switch picture {
        case .asset(let id): return [base, ("standby-image", .image(assetId: id), false)]
        case .message(let words):
            guard let art = OverlayPlanner.text(Paragraphs(body: words), standbyStyle, frame, design) else { return [base] }
            return [base, ("standby-words", art, false)]
        }
    }

    private static let standbyStyle = TextStyle(size: 0.055, color: "#FFFFFFFF", bold: true, align: .center, outlineColor: nil)

    private func overlay(_ layer: Layer, _ input: Input, _ canvas: Canvas, _ drawn: inout Set<String>) -> DrawItem? {
        if case .pinnedComment(let l) = layer, !pins.isShown(hideAfterMs: l.hideAfterMs, nowMs: input.nowMs) { return nil }
        guard let artwork = OverlayPlanner.artwork(
            layer, content: input.overlay, clockText: { clock.format($0, epochMs: input.epochMs) }, canvas: design, moving: input.allowsMotion
        ) else { return nil }
        var look = AlertTimeline.Look(opacity: 1, scale: 1)
        // 消したコメントや、別の人の通知を、一瞬でも出さない。
        var allowStale = true
        switch layer {
        case .alert(let l):
            guard let now = alerts.look(durationMs: l.durationMs, nowMs: input.nowMs) else { return nil }
            look = now
            allowStale = false
        case .pinnedComment: allowStale = false
        default: break
        }
        drawn.insert(layer.id)
        guard let ready = artworks.request(layer.id, artwork, allowStale: allowStale) else { return nil }
        if case .text(let l) = layer, input.allowsMotion, l.motion != .none {
            guard let moved = TextMotions.look(
                l.motion, frame: l.frame, content: canvas.content(ready, l.frame), speed: Self.scrollPerSec / l.frame.width, nowMs: input.nowMs
            ) else { return nil }
            var item = canvas.picture(.init(image: ready.image, content: moved.content), moved.frame, l.opacity * moved.opacity)
            item.uv = moved.uv
            return item
        }
        return canvas.picture(ready, layer.frame, layer.opacity * look.opacity, scale: look.scale)
    }

    /// 描き先の大きさに合わせて、置き場所を計算する。
    private struct Canvas {
        let width: Int
        let height: Int
        let design: DesignCanvas

        func fitted(_ shape: SourceShape, _ frame: Frame) -> Frame {
            let (w, h) = shape.upright
            return ContentRect.fittedFrame(contentW: w, contentH: h, frame: frame, canvasW: design.width, canvasH: design.height)
        }

        func content(_ ready: ArtworkStore.Ready, _ frame: Frame) -> ContentRect {
            ready.content ?? ContentRect.fitInside(
                contentW: ready.image.width, contentH: ready.image.height, frame: frame, canvasW: design.width, canvasH: design.height
            )
        }

        func video(
            _ source: Source, _ frame: Frame, _ opacity: Float, radius: Float = 0, mirrored: Bool = false, beauty: BeautyPlan? = nil
        ) -> DrawItem {
            var shape = source.shape
            shape.mirrored = shape.mirrored != mirrored
            let (w, h) = (frame.width * Float(width), frame.height * Float(height))
            return DrawItem(
                image: source.image, position: Geometry.placement(frame, canvasW: width, canvasH: height), uv: Geometry.crop(shape, layerW: w, layerH: h),
                opacity: opacity, isVideo: true, beauty: beauty, width: w, height: h, cornerRadius: min(w, h) / 2 * radius
            )
        }

        func picture(_ ready: ArtworkStore.Ready, _ frame: Frame, _ opacity: Float, scale: Float = 1, fills: Bool = false) -> DrawItem {
            let content = fills ? .full : content(ready, frame)
            return DrawItem(
                image: ready.image, position: Geometry.placement(frame, canvasW: width, canvasH: height, content: content, scale: scale), uv: .identity,
                opacity: opacity, isVideo: false, beauty: nil,
                width: frame.width * content.width * Float(width), height: frame.height * content.height * Float(height), cornerRadius: 0
            )
        }
    }
}
