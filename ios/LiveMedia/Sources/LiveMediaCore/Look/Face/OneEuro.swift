/// 止まっているときは揺れを消し、動いたときは遅れないようにする低域通過（One Euro Filter、Casiez ほか 2012）。
/// 値をまとめて扱う。論文の式を自分で書いたもの。
struct OneEuro<Value: SIMD<Float>> {
    private let minCutoffHz: Float
    private let beta: Float
    private let speedCutoffHz: Float
    private(set) var value: [Value] = []
    /// 1秒あたりの動き。
    private(set) var speed: [Value] = []

    init(minCutoffHz: Float, beta: Float, speedCutoffHz: Float = 1.5) {
        self.minCutoffHz = minCutoffHz
        self.beta = beta
        self.speedCutoffHz = speedCutoffHz
    }

    /// 次の値から、平らにせずに始める。いまの値は残す。
    mutating func reset() { started = false }

    private var started = false

    mutating func next(_ input: [Value], dtSec: Float) {
        guard started, dtSec > 0 else {
            value = input
            speed = [Value](repeating: .zero, count: input.count)
            started = true
            return
        }
        func weight(_ cutoffHz: Float) -> Float {
            let r = 2 * Float.pi * cutoffHz * dtSec
            return r / (r + 1)
        }
        let forSpeed = weight(speedCutoffHz)
        for i in input.indices {
            for k in 0..<Value.scalarCount {
                speed[i][k] += forSpeed * ((input[i][k] - value[i][k]) / dtSec - speed[i][k])
                value[i][k] += weight(minCutoffHz + beta * abs(speed[i][k])) * (input[i][k] - value[i][k])
            }
        }
    }
}
