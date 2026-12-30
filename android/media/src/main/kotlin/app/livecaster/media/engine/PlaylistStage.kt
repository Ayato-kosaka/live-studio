package app.livecaster.media.engine

import app.livecaster.core.scene.Layer
import app.livecaster.media.AssetResolver
import app.livecaster.media.gl.ContentRect
import app.livecaster.media.gl.DrawItem
import app.livecaster.media.gl.Geometry
import app.livecaster.media.input.FeedAudio
import app.livecaster.media.input.FrameRequest
import app.livecaster.media.overlay.Artwork
import app.livecaster.media.overlay.DesignCanvas
import app.livecaster.media.overlay.OverlayTextures
import app.livecaster.media.playlist.PlaylistPlayer

/**
 * 動画・画像・曲を順に流す貼り付け（F-22）の、映像の側。GL のスレッドだけから使う。
 * 場面に出ているあいだだけ [PlaylistPlayer] を持ち、出ていなければ復号器もスレッドも無い。
 */
internal class PlaylistStage(
    private val assets: AssetResolver,
    private val openVideo: (PlaylistPlayer, onFrame: () -> Unit) -> VideoSource,
    private val onAudio: (FeedAudio?) -> Unit,
) {
    private class Open(val player: PlaylistPlayer) {
        lateinit var video: VideoSource

        /** いま画面に出しているもの。次の絵が届くまでは、前のものを出し続ける。 */
        var shown: PlaylistPlayer.Now = PlaylistPlayer.Now.Nothing
    }

    private var open: Open? = null

    /** [layer] は、場面に出ているもの。無ければ null。 */
    fun sync(layer: Layer.Playlist?, paused: Boolean, request: FrameRequest) {
        val current = open
        if (current != null && layer != null && current.player.assetIds == layer.assetIds && current.player.stillMs == layer.stillMs) {
            current.player.loop = layer.loop
            current.player.volume = layer.volume
            current.player.paused = paused
            return
        }
        close()
        if (layer == null || layer.assetIds.isEmpty()) return
        val player = PlaylistPlayer(assets, layer.assetIds, layer.stillMs, layer.loop, layer.volume)
        player.paused = paused
        val next = Open(player)
        // 動画の1コマ目が届いてから切り替える。先に切り替えると、前の動画の終わりが一瞬だけ出る。
        next.video = openVideo(player) { next.shown = player.now.takeIf { it is PlaylistPlayer.Now.Video } ?: next.shown }
        open = next
        next.video.open(request)
        onAudio(player)
    }

    fun item(layer: Layer.Playlist, design: DesignCanvas, stills: OverlayTextures): DrawItem? {
        val current = open ?: return null
        val now = current.player.now
        when (now) {
            PlaylistPlayer.Now.Nothing -> current.shown = now
            is PlaylistPlayer.Now.Still ->
                if (stills.request(layer.id, Artwork.Image(now.assetId), allowStale = false) != null) current.shown = now
            PlaylistPlayer.Now.Video -> Unit
        }
        return when (current.shown) {
            PlaylistPlayer.Now.Nothing -> null
            is PlaylistPlayer.Now.Still -> {
                val wanted = (now as? PlaylistPlayer.Now.Still ?: current.shown as PlaylistPlayer.Now.Still).assetId
                stills.request(layer.id, Artwork.Image(wanted), allowStale = true)?.let { ready ->
                    DrawItem.Picture(
                        texture = ready.texture,
                        external = false,
                        textureMatrix = Geometry.FLIP_Y,
                        frame = layer.frame,
                        opacity = layer.opacity,
                        content = ContentRect.fitInside(ready.width, ready.height, layer.frame, design.width, design.height),
                    )
                }
            }
            PlaylistPlayer.Now.Video -> current.video.takeIf { it.hasImage }?.let { video ->
                val shape = checkNotNull(video.shape)
                val frame = ContentRect.fittedFrame(shape.width, shape.height, layer.frame, design.width, design.height)
                DrawItem.Picture(video.texture, external = true, video.matrix, frame, layer.opacity)
            }
        }
    }

    fun close() {
        val old = open ?: return
        open = null
        onAudio(null)
        old.video.dispose()
    }
}
