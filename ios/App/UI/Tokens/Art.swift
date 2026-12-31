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
    // 顔と色の見本。列には、`FaceItem.picture` の名前で引いて出す
    case faceNone = "face_none"
    case facePClear = "face_p_clear", facePCool = "face_p_cool", facePCrisp = "face_p_crisp", facePGala = "face_p_gala", facePMono = "face_p_mono",
        facePNatural = "face_p_natural", facePNight = "face_p_night", facePSharp = "face_p_sharp", facePSweet = "face_p_sweet",
        facePTidy = "face_p_tidy", facePWarm = "face_p_warm"
    case faceIBridge = "face_i_bridge", faceIBright = "face_i_bright", faceICheek = "face_i_cheek", faceIChin = "face_i_chin",
        faceIContour = "face_i_contour", faceICorner = "face_i_corner", faceIDark = "face_i_dark", faceIEyedist = "face_i_eyedist",
        faceIEyes = "face_i_eyes", faceIEyesize = "face_i_eyesize", faceIEyetilt = "face_i_eyetilt", faceIForehead = "face_i_forehead",
        faceIGloss = "face_i_gloss", faceIJaw = "face_i_jaw", faceILine = "face_i_line", faceIMsize = "face_i_msize", faceISlim = "face_i_slim",
        faceISmooth = "face_i_smooth", faceITeeth = "face_i_teeth", faceITone = "face_i_tone", faceIWing = "face_i_wing"
    case faceMBare = "face_m_bare", faceMChestnut = "face_m_chestnut", faceMCoral = "face_m_coral", faceMCrimson = "face_m_crimson",
        faceMDew = "face_m_dew", faceMRose = "face_m_rose", faceMSakura = "face_m_sakura", faceMStage = "face_m_stage"
    case faceXCat = "face_x_cat", faceXFlowers = "face_x_flowers", faceXGlasses = "face_x_glasses"
    case faceCAsatsuyu = "face_c_asatsuyu", faceCFilm = "face_c_film", faceCKomorebi = "face_c_komorebi", faceCMinamo = "face_c_minamo",
        faceCNone = "face_c_none", faceCSango = "face_c_sango", faceCSuhada = "face_c_suhada", faceCSumi = "face_c_sumi",
        faceCTBright = "face_c_t_bright", faceCTContrast = "face_c_t_contrast", faceCTVivid = "face_c_t_vivid", faceCTWarm = "face_c_t_warm",
        faceCUsugumori = "face_c_usugumori", faceCYozora = "face_c_yozora", faceCYuubae = "face_c_yuubae"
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
