extension Layer {
    /// この貼り付けを止める機能。止められないもの（カメラ・文字・画像・時計・投げ銭の通知など）は nil。
    public var feature: Feature? {
        switch self {
        case .widget: .widget
        case .feed(let feed): feed.source == .externalCamera ? .externalCamera : .screenShare
        case .playlist: .playlist
        case .comments: .commentOverlay
        case .captions: .captions
        case .cameraPip: .dualCamera
        case .qr: .qr
        case .drawing: .drawing
        case .camera, .image, .text, .clock, .pinnedComment, .alert: nil
        }
    }
}

extension Scene {
    /// 見えている貼り付けが使っている機能。
    public var featuresInUse: Set<Feature> {
        var used: Set<Feature> = []
        for layer in layers where layer.visible {
            if let feature = layer.feature { used.insert(feature) }
            if case .text(let text) = layer, text.motion != .none { used.insert(.motion) }
        }
        return used
    }
}
