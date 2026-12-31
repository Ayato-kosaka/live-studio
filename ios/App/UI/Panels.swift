import LiveApp
import LiveCore
import LiveMediaCore
import LiveStream
import SwiftUI

/// 準備と配信中の、下から出す板の中身。
struct PanelContent: View {
    let kind: PanelKind
    @Binding var panel: PanelKind?
    /// 配信中だけ渡す。
    var startDrawing: (() -> Void)?
    var desk: MoreDesk?

    private func close() { panel = nil }

    var body: some View {
        switch kind {
        case .destination: DestinationPanel(onClose: close)
        case .scenes: ScenePanel(onClose: close)
        case .effects: EffectsPanel(onClose: close)
        case .more: MorePanel(panel: $panel, startDrawing: startDrawing, desk: desk)
        case .camera: CameraPanel(onClose: close)
        case .sound: SoundPanel(onClose: close)
        case .reactions: ReactionPanel(onClose: close)
        case .ads: AdsPanel(onClose: close)
        case .status: StatusPanel(onTitle: { panel = .broadcast }, onClose: close)
        case .end: EndPanel(onClose: close)
        case .broadcast: BroadcastPanel(onClose: close)
        case .publicChat: PublicChatPanel(onClose: close)
        }
    }
}

enum PanelKind: String, Identifiable {
    case destination
    case scenes
    case effects
    case more
    case camera
    case sound
    case reactions
    case ads
    case status
    case end
    case broadcast
    case publicChat

    var id: String { rawValue }
}
