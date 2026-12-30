/// 顔を探すモデルと、点を取るモデル。どちらも MediaPipe が公開しているもの（Apache-2.0）で、端末の中だけで動く。
/// 配信に使う版は LiteRT（`ios/LiveFace`）。1本の列から使う。
public protocol FaceNets: AnyObject {
    /// `rgb` は 128x128、上の行から、-1〜1。`boxes` は 896x16、`scores` は 896。
    func detect(_ rgb: [Float], boxes: inout [Float], scores: inout [Float]) throws
    /// `rgb` は 256x256、0〜1。`points` は 478x3（切り抜きの画素）。返すのは、顔が写っている確かさ。
    func landmarks(_ rgb: [Float], points: inout [Float]) throws -> Float
}

public enum FaceNetShape {
    public static let detectSize = 128
    public static let meshSize = 256
    public static let boxes = 896
    public static let boxValues = 16
}
