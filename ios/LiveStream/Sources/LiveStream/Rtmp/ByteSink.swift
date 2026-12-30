import Foundation

/// 使い回す書き込み先。1コマごとに配列を作り直さないために使う。数は大きい桁から書く。
struct ByteSink {
    private(set) var bytes: [UInt8]

    init(capacity: Int = 256) {
        bytes = []
        bytes.reserveCapacity(capacity)
    }

    var count: Int { bytes.count }

    mutating func clear() { bytes.removeAll(keepingCapacity: true) }

    mutating func u8(_ value: Int) { bytes.append(UInt8(truncatingIfNeeded: value)) }

    mutating func u16(_ value: Int) {
        u8(value >> 8)
        u8(value)
    }

    mutating func u24(_ value: Int) {
        u8(value >> 16)
        u16(value)
    }

    mutating func u32(_ value: Int64) {
        u16(Int(truncatingIfNeeded: value >> 16))
        u16(Int(truncatingIfNeeded: value))
    }

    mutating func u32LittleEndian(_ value: Int64) {
        for shift in stride(from: 0, to: 32, by: 8) { u8(Int(truncatingIfNeeded: value >> shift)) }
    }

    mutating func f64(_ value: Double) {
        let bits = Int64(bitPattern: value.bitPattern)
        u32(bits >> 32)
        u32(bits)
    }

    mutating func append(_ source: some Collection<UInt8>) { bytes.append(contentsOf: source) }

    mutating func append(_ source: UnsafeRawBufferPointer) { bytes.append(contentsOf: source) }
}
