import SwiftUI
import UIKit

/// 切り貼りの絵。見る所だけに使い、押す所には線の絵（`AppIcon`）を使う。足し方は docs/ui-ios.md。
/// 値は `Resources/Art` のファイルの名前。
enum Art: String, CaseIterable, Sendable {
    // 投げ銭。額で選ぶときは `giftArt`
    case gift1 = "gift_1"
    case gift2 = "gift_2"
    case gift3 = "gift_3"
    case gift4 = "gift_4"
    case gift5 = "gift_5"
    case gift6 = "gift_6"
    case gift7 = "gift_7"
    // 反応と演出
    case popper
    case reactBang = "react_bang"
    case reactClap = "react_clap"
    case reactHeart = "react_heart"
    case reactLaugh = "react_laugh"
    case reactSad = "react_sad"
    // 持つ手。画面の穴の場所は `handHole`
    case handLeft = "hand_left"
    case handRight = "hand_right"
    // 初回の案内
    case welcome
    case permission
    case connect
    case swipe
    // 準備の画面で、カメラが開くまでの空。`skyArt` で時刻から選ぶ
    case skyMorning = "sky_morning"
    case skyNoon = "sky_noon"
    case skyEvening = "sky_evening"
    case skyNight = "sky_night"
    // 端末の画面と、場面の見取り図の中に見せる景色。色のある写真は、その枠の中だけに置く
    case viewHarbor = "view_harbor"
    case viewCanal = "view_canal"
    case viewRain = "view_rain"
    case viewBeach = "view_beach"
    case viewTram = "view_tram"
    case viewPath = "view_path"
    // 配信の状態
    case call
    case refused
    case hot
    case micOff = "mic_off"
    case cameraOff = "camera_off"
    case ended
    case battery
    case key
    case photo
    case plane
    case lostRight = "lost_right"
    case lostLeft = "lost_left"
    // 設定・記録・予約・管理の頭
    case mark
    case micPhone = "mic_phone"
    case micWireless = "mic_wireless"
    case micEarphone = "mic_earphone"
    case armband
    case cast
    /// 2台の端末を並べて持つ
    case duo
    case clock
    case horn
    case noRecord = "no_record"
    case ear
    case pocket
    case remote
    case noComment = "no_comment"
    // 配信の絵に重ねる物・場面の下地
    case framePaper = "frame_paper"
    case frameInk = "frame_ink"
    case frameTown = "frame_town"
    case stickerShoe = "sticker_shoe"
    case stickerSun = "sticker_sun"
    case stickerArrow = "sticker_arrow"
    case stickerRain = "sticker_rain"
    case stickerPoint = "sticker_point"
    case stickerBubble = "sticker_bubble"
    case tagArrow = "tag_arrow"
    case tagInk = "tag_ink"
    case tagTorn = "tag_torn"
    case tagTicket = "tag_ticket"
    case sceneMove = "scene_move"
    case sceneRest = "scene_rest"
    case sceneStart = "scene_start"
    // 保存するまとめの画像の台紙
    case recap1 = "recap_1"
    case recap2 = "recap_2"
    case recap3 = "recap_3"

    /// 読み上げの名前。nil の絵は飾りなので、読み上げない。
    var label: String? {
        switch self {
        case .gift1: "コーヒー"
        case .gift2: "レモンソーダ"
        case .gift3: "ソフトクリーム"
        case .gift4: "温かい麺"
        case .gift5: "花束"
        case .gift6: "風船"
        case .gift7: "花火のケーキ"
        case .handLeft: "左手で持ち、左の親指が画面に届いている"
        case .handRight: "右手で持ち、右の親指が画面に届いている"
        case .framePaper: "紙の枠"
        case .frameInk: "墨の枠"
        case .frameTown: "町の枠"
        case .stickerShoe: "くつのシール"
        case .stickerSun: "はれのシール"
        case .stickerArrow: "矢印のシール"
        case .stickerRain: "あめのシール"
        case .stickerPoint: "指さしのシール"
        case .stickerBubble: "吹き出しのシール"
        case .sceneMove: "移動中"
        case .sceneRest: "休む"
        case .sceneStart: "まもなく"
        default: nil
        }
    }

    /// 一度読んだ絵は OS が覚えておき、メモリが足りなくなれば捨てる。
    var image: UIImage? { UIImage(named: rawValue + ".webp") }
}

/// 投げ銭の7段。左は円の下限。
let giftTiers: [(yen: Int64, art: Art)] = [
    (100, .gift1), (200, .gift2), (500, .gift3), (1_000, .gift4), (2_000, .gift5), (5_000, .gift6), (10_000, .gift7),
]

/// 投げ銭の額（円）の絵。札でも一覧でも同じ絵を使い、大きさだけを変える。
func giftArt(yen: Int64) -> Art { giftTiers.last { yen >= $0.yen }?.art ?? .gift1 }

/// 持つ手の絵の、画面の穴。絵の幅と高さに対する割合。
let handHole = CGRect(x: 286.0 / 1034, y: 230.0 / 1546, width: 448.0 / 1034, height: 892.0 / 1546)

/// 切り貼りの絵を、縦横の比を変えずに枠へ収める。大きさは `.frame` で決める（周りの字の大きさには合わせない）。
struct ArtImage: View {
    let art: Art
    var mode = ContentMode.fit

    init(_ art: Art, mode: ContentMode = .fit) {
        self.art = art
        self.mode = mode
    }

    var body: some View {
        if let image = art.image {
            Image(uiImage: image).resizable().aspectRatio(contentMode: mode)
                .accessibilityLabel(art.label ?? "")
                .accessibilityHidden(art.label == nil)
        }
    }
}
