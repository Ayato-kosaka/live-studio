import Foundation
import LiveMediaCore
import TensorFlowLiteC

/// LiteRT の CPU（XNNPACK）で、顔を探すモデルと点を取るモデルを動かす。GPU は合成が使っているので取り合わせない。
/// 1本の列から使う。
public final class LiteRtNets: FaceNets {
    struct Failure: Error, CustomStringConvertible {
        let description: String
    }

    private let detector: Net
    private let mesh: Net
    // 形と名前で選ぶ。並びは版で変わりうる。
    private let boxes, scores, points, presence: Int32

    /// `directory` に `face_detector.tflite` と `face_landmarks_detector.tflite` があること。
    public init(directory: URL) throws {
        detector = try Net(directory.appending(path: "face_detector.tflite"))
        mesh = try Net(directory.appending(path: "face_landmarks_detector.tflite"))
        boxes = try detector.output { $0.count == FaceNetShape.boxes * FaceNetShape.boxValues }
        scores = try detector.output { $0.count == FaceNetShape.boxes }
        points = try mesh.output { $0.count == FaceMesh.points * 3 }
        presence = try mesh.output { $0.name == "Identity_1" }
    }

    public func detect(_ rgb: [Float], boxes: inout [Float], scores: inout [Float]) throws {
        try detector.run(rgb)
        try detector.read(self.boxes, into: &boxes)
        try detector.read(self.scores, into: &scores)
    }

    public func landmarks(_ rgb: [Float], points: inout [Float]) throws -> Float {
        try mesh.run(rgb)
        try mesh.read(self.points, into: &points)
        var sure: [Float] = [0]
        try mesh.read(presence, into: &sure)
        return sure[0]
    }
}

/// モデル1つ。C の口が返すものの持ち主。
private final class Net {
    private static let threads: Int32 = 2

    private let name: String
    /// モデルの中身。動かしているあいだ読まれるので、場所を動かさない。
    private let bytes: UnsafeMutableRawBufferPointer
    private var model: OpaquePointer?
    private var speedUp: UnsafeMutablePointer<TfLiteDelegate>?
    private var interpreter: OpaquePointer?

    init(_ file: URL) throws {
        name = file.lastPathComponent
        let data = try Data(contentsOf: file)
        bytes = .allocate(byteCount: data.count, alignment: 16)
        data.copyBytes(to: bytes)
        guard let model = TfLiteModelCreate(bytes.baseAddress, bytes.count), let options = TfLiteInterpreterOptionsCreate() else {
            throw failure("モデルを読めない")
        }
        self.model = model
        defer { TfLiteInterpreterOptionsDelete(options) }
        TfLiteInterpreterOptionsSetNumThreads(options, Self.threads)
        var fast = TfLiteXNNPackDelegateOptionsDefault()
        fast.num_threads = Self.threads
        speedUp = TfLiteXNNPackDelegateCreate(&fast)
        TfLiteInterpreterOptionsAddDelegate(options, speedUp)
        interpreter = TfLiteInterpreterCreate(model, options)
        guard interpreter != nil, TfLiteInterpreterAllocateTensors(interpreter) == kTfLiteOk else { throw failure("動かす用意ができない") }
    }

    deinit {
        // 使う側から順に手放す。
        TfLiteInterpreterDelete(interpreter)
        TfLiteXNNPackDelegateDelete(speedUp)
        TfLiteModelDelete(model)
        bytes.deallocate()
    }

    private func failure(_ what: String) -> LiteRtNets.Failure { .init(description: "\(name): \(what)") }

    func output(_ wanted: ((name: String, count: Int)) -> Bool) throws -> Int32 {
        for i in 0..<TfLiteInterpreterGetOutputTensorCount(interpreter) {
            guard let tensor = TfLiteInterpreterGetOutputTensor(interpreter, i), TfLiteTensorType(tensor) == kTfLiteFloat32 else { continue }
            if wanted((String(cString: TfLiteTensorName(tensor)), TfLiteTensorByteSize(tensor) / MemoryLayout<Float>.size)) { return i }
        }
        throw failure("思った形の出力が無い")
    }

    func run(_ input: [Float]) throws {
        let copied = input.withUnsafeBytes { TfLiteTensorCopyFromBuffer(TfLiteInterpreterGetInputTensor(interpreter, 0), $0.baseAddress, $0.count) }
        guard copied == kTfLiteOk, TfLiteInterpreterInvoke(interpreter) == kTfLiteOk else { throw failure("動かない") }
    }

    func read(_ index: Int32, into out: inout [Float]) throws {
        let copied = out.withUnsafeMutableBytes { TfLiteTensorCopyToBuffer(TfLiteInterpreterGetOutputTensor(interpreter, index), $0.baseAddress, $0.count) }
        guard copied == kTfLiteOk else { throw failure("答えを読めない") }
    }
}
