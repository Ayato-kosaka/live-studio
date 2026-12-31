import LiveApp
import LiveCore

/// 画面の外（`LiveApp`・`LiveCore`）で決まる物と、アイコンの組。
extension AppIcon {
    init(_ notice: ScreenNotice.Icon) {
        self = switch notice {
        case .warning: .warning
        case .cameraOff: .cameraOff
        case .micOff: .micOff
        case .signalOff: .signalOff
        case .signal: .signal
        case .battery: .battery
        case .heat: .heat
        case .storage: .storage
        case .call: .call
        case .auto: .auto
        case .wait: .wait
        case .playlist: .playlist
        case .screen: .portrait
        case .comment: .comment
        case .music: .music
        case .captions: .captions
        }
    }
}

extension Layer {
    var icon: AppIcon {
        switch self {
        case .camera: .camera
        case .cameraPip: .inset
        case .image: .image
        case .text: .text
        case .clock: .clock
        case .pinnedComment: .pin
        case .alert: .heart
        case .widget: .web
        case .feed(let feed): feed.source == .screen ? .portrait : .camera
        case .playlist: .playlist
        case .qr: .qrCode
        case .comments: .comment
        case .captions: .captions
        case .drawing: .draw
        }
    }
}

extension AssetKind {
    var icon: AppIcon {
        switch self {
        case .image: .image
        case .animation: .library
        case .video: .film
        case .audio: .music
        }
    }
}

extension ReactionKind {
    /// 切り貼りの絵が無い2つは、近い絵で代える。
    var art: Art {
        switch self {
        case .laugh: .reactLaugh
        case .surprise: .reactBang
        case .love: .reactHeart
        case .sad: .reactSad
        case .angry: .hot
        case .clap: .reactClap
        case .cheer: .popper
        case .thanks: .gift5
        }
    }
}
