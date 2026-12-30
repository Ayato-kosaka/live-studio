/// 顔の位置を数える座標。カメラの絵を立てて、見せる向きに左右を合わせたもの。左上が (0, 0)、単位は画素。
struct ViewSpace {
    let width: Int
    let height: Int
    /// 立てた元の絵 → 絵の中の位置。
    let toImage: Affine

    init(_ source: SourceShape) {
        (width, height) = source.upright
        let (w, h) = (Float(width), Float(height))
        toImage = Geometry.crop(source, layerW: w, layerH: h).after(Affine(ax: 1 / w, bx: 0, cx: 0, ay: 0, by: 1 / h, cy: 0))
    }
}
