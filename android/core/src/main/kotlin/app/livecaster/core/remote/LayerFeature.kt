package app.livecaster.core.remote

import app.livecaster.core.scene.FeedSource
import app.livecaster.core.scene.Layer
import app.livecaster.core.scene.Scene
import app.livecaster.core.scene.TextMotion

/** この貼り付けを止める機能。止められないもの（カメラ・文字・画像・時計・投げ銭の通知など）は null。 */
val Layer.feature: Feature?
    get() = when (this) {
        is Layer.Widget -> Feature.WIDGET
        is Layer.Feed -> when (source) {
            FeedSource.EXTERNAL_CAMERA -> Feature.EXTERNAL_CAMERA
            FeedSource.SCREEN -> Feature.SCREEN_SHARE
        }
        is Layer.Playlist -> Feature.PLAYLIST
        is Layer.Comments -> Feature.COMMENT_OVERLAY
        is Layer.Captions -> Feature.CAPTIONS
        is Layer.CameraPip -> Feature.DUAL_CAMERA
        is Layer.Qr -> Feature.QR
        is Layer.Drawing -> Feature.DRAWING
        is Layer.Camera, is Layer.Image, is Layer.Text, is Layer.Clock, is Layer.PinnedComment, is Layer.Alert -> null
    }

/** 見えている貼り付けが使っている機能。 */
fun Scene.featuresInUse(): Set<Feature> = layers.filter(Layer::visible).flatMapTo(mutableSetOf()) { layer ->
    listOfNotNull(layer.feature, Feature.MOTION.takeIf { layer is Layer.Text && layer.motion != TextMotion.NONE })
}
