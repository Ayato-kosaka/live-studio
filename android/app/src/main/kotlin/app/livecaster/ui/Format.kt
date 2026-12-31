package app.livecaster.ui

import app.livecaster.core.chat.ChatEvent
import app.livecaster.core.control.QualityTarget
import app.livecaster.core.control.Resolution
import app.livecaster.core.control.ThermalLevel
import app.livecaster.core.youtube.Privacy
import app.livecaster.live.HeatCut
import app.livecaster.live.LiveStatus
import app.livecaster.live.StartFailure
import app.livecaster.stream.PublishState
import java.time.Instant
import java.time.ZoneId
import java.time.format.DateTimeFormatter
import java.util.Locale

/** `1:02:03`・`4:05`。 */
fun clockText(ms: Long): String {
    val total = (ms / 1_000).coerceAtLeast(0)
    val hours = total / 3_600
    val minutes = total / 60 % 60
    val seconds = total % 60
    return if (hours > 0) "%d:%02d:%02d".format(Locale.ROOT, hours, minutes, seconds) else "%d:%02d".format(Locale.ROOT, minutes, seconds)
}

/** `1時間2分`・`45秒`。 */
fun durationText(ms: Long): String {
    val total = (ms / 1_000).coerceAtLeast(0)
    val hours = total / 3_600
    val minutes = total / 60 % 60
    return when {
        hours > 0 -> if (minutes > 0) "${hours}時間${minutes}分" else "${hours}時間"
        minutes > 0 -> "${minutes}分"
        else -> "${total}秒"
    }
}

fun speedText(kbps: Int): String = "%.1f Mbps".format(Locale.ROOT, kbps / 1_000f)

fun temperatureText(celsius: Float): String = "%.0f℃".format(Locale.ROOT, celsius)

fun countText(count: Long): String = "%,d".format(Locale.ROOT, count)

/** あと何秒か。1分を超えても秒で出す（遅らせる長さと見比べるため）。 */
fun secondsText(ms: Long): String = "${(ms.coerceAtLeast(0) + 999) / 1_000}秒"

fun sizeText(bytes: Long): String = when {
    bytes >= 1_000_000_000 -> "%.1f GB".format(Locale.ROOT, bytes / 1e9)
    bytes >= 1_000_000 || bytes == 0L -> "%.0f MB".format(Locale.ROOT, bytes / 1e6)
    else -> "%.0f KB".format(Locale.ROOT, bytes / 1e3)
}

fun qualityText(target: QualityTarget): String = "${resolutionText(target.resolution)}・${target.fps}コマ"

fun resolutionText(resolution: Resolution): String = "${resolution.shortSide}p"

fun privacyText(privacy: Privacy): String = when (privacy) {
    Privacy.PUBLIC -> "公開"
    Privacy.UNLISTED -> "限定公開"
    Privacy.PRIVATE -> "非公開"
}

private val DATE_TIME = DateTimeFormatter.ofPattern("M月d日 H:mm", Locale.JAPAN)

fun dateTimeText(epochMs: Long, zone: ZoneId = ZoneId.systemDefault()): String = DATE_TIME.format(Instant.ofEpochMilli(epochMs).atZone(zone))

private val TIME = DateTimeFormatter.ofPattern("H:mm", Locale.JAPAN)

fun timeText(epochMs: Long, zone: ZoneId = ZoneId.systemDefault()): String = TIME.format(Instant.ofEpochMilli(epochMs).atZone(zone))

private val DATE = DateTimeFormatter.ofPattern("M月d日（E）", Locale.JAPAN)

fun dateText(epochMs: Long, zone: ZoneId = ZoneId.systemDefault()): String = DATE.format(Instant.ofEpochMilli(epochMs).atZone(zone))

/** 理由と、次にすること。 */
data class Guidance(val title: String, val body: String)

fun StartFailure.guidance(): Guidance = when (this) {
    StartFailure.NO_STREAM_KEY -> Guidance("配信キーを入れてください", "保存した配信キーを読めませんでした。もう一度入れると配信できます。")
    StartFailure.PERMISSION -> Guidance("カメラとマイクを使えません", "端末の設定で、カメラとマイクを許可してください。")
    StartFailure.CAMERA -> Guidance("カメラを開けません", "カメラを使っているアプリを閉じてから、もう一度始めてください。")
    StartFailure.MICROPHONE -> Guidance("マイクを使えません", "通話や録音をしているアプリを閉じてから、もう一度始めてください。")
    StartFailure.ENCODER -> Guidance("映像を作れません", "設定で解像度を下げるか、端末を再起動してください。")
    StartFailure.REJECTED -> Guidance("YouTube に断られました", "配信キーが合っているか、別の端末で同じキーを使っていないか確かめてください。")
    StartFailure.SIGN_IN -> Guidance("ログインし直してください", "YouTube のログインが切れています。")
    StartFailure.LIVE_NOT_ENABLED -> Guidance("ライブ配信が有効になっていません", "YouTube でライブ配信を有効にしてください。初めてのときは、使えるまで最大24時間かかります。")
    StartFailure.QUOTA -> Guidance("今日はログインでの配信を始められません", "YouTube の1日の上限に達しました。配信キーなら配信できます。")
    StartFailure.NETWORK -> Guidance("YouTube につながりません", "回線を確かめて、もう一度始めてください。")
    StartFailure.BROADCAST_ENDED -> Guidance("この配信は終わっています", "新しい配信を始めてください。")
    StartFailure.BACKGROUND -> Guidance("配信を始められませんでした", "アプリを開いたまま、もう一度始めてください。")
    StartFailure.OTHER -> Guidance("配信を始められませんでした", "もう一度始めてください。続くときは、設定の「要望を送る」から知らせてください。")
}

/** 投げ銭・加入の見出し。普通のコメントなら null。 */
fun ChatEvent.headline(): String? = when (this) {
    is ChatEvent.SuperChat -> amount.display
    is ChatEvent.SuperSticker -> "${amount.display}・ステッカー"
    is ChatEvent.NewMember -> if (isUpgrade) "メンバーの段が上がりました" else "メンバーになりました"
    is ChatEvent.MemberMilestone -> "メンバー $months か月"
    is ChatEvent.MembershipGift -> "メンバーシップを${count}人に贈りました"
    is ChatEvent.MembershipGiftReceived -> "メンバーシップを受け取りました"
    is ChatEvent.Gift -> if (comboCount > 1) "$name × $comboCount" else name
    is ChatEvent.Poll -> if (isOpen) "投票が始まりました" else "投票が終わりました"
    is ChatEvent.Text, is ChatEvent.Notice, is ChatEvent.Deleted, is ChatEvent.UserBanned -> null
}

fun ChatEvent.body(): String = when (this) {
    is ChatEvent.Text -> text
    is ChatEvent.SuperChat -> text
    is ChatEvent.SuperSticker -> altText
    is ChatEvent.MemberMilestone -> text
    is ChatEvent.NewMember -> level
    is ChatEvent.MembershipGift -> level
    is ChatEvent.MembershipGiftReceived -> level
    is ChatEvent.Gift -> if (jewels > 0) "${countText(jewels.toLong())} Jewels" else altText
    is ChatEvent.Poll -> question
    is ChatEvent.Notice -> text
    is ChatEvent.Deleted, is ChatEvent.UserBanned -> ""
}

/**
 * 熱のために落としているものを1文で。何も落としていなければ null。
 * 配信中の画面・省電力表示・配信の状態は、どれもこの文をそのまま出す。
 */
fun LiveStatus.heatText(): String? {
    val quality = quality ?: return null
    if (heat.isEmpty()) return null
    val size = listOfNotNull(
        "${quality.resolution.shortSide}p".takeIf { HeatCut.RESOLUTION in heat },
        "${quality.fps}コマ".takeIf { HeatCut.FPS in heat },
    )
    val face = listOf(HeatCut.ACCESSORY to "飾り", HeatCut.MAKEUP to "メイク", HeatCut.SKIN to "肌の補正", HeatCut.SHAPE to "顔の形の補正").filter { it.first in heat }
    // 顔の形は最後まで残すので、それまで消えていれば、使っていた分は全部消えている。
    val names = if (face.size > 1 && HeatCut.SHAPE in heat) listOf("顔の補正") else face.map { it.second }
    val stopped = names + listOfNotNull("字幕".takeIf { HeatCut.CAPTIONS in heat })
    val parts = listOfNotNull(
        (size.joinToString("・") + "に" to "下げ").takeIf { size.isNotEmpty() },
        (stopped.joinToString("・") + "を" to "止め").takeIf { stopped.isNotEmpty() },
        ("小窓を写真に" to "し").takeIf { HeatCut.INSET in heat },
    )
    val cause = if (quality.thermalLevel >= ThermalLevel.HOT) "本体が熱いので、" else "本体が温まってきたので、"
    return parts.joinToString("、", prefix = cause, postfix = "ています。") { it.first + it.second }
}

/** コメントのやり直しが続いているとき。送信も切れていたら、「配信は続いています」とは書かない。 */
fun LiveStatus.chatStalledText(): String? = when {
    !chatStalled -> null
    publish is PublishState.Live -> "コメントを読み直しています。配信は続いています。"
    else -> "コメントを読み直しています。"
}
