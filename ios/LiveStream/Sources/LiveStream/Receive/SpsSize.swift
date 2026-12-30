import Foundation

/// H.264 の SPS から、切り抜いたあとの絵の大きさを読む。読めなければ `ProtocolError`。
enum SpsSize {
    private static let withChroma: Set<UInt8> = [100, 110, 122, 244, 44, 83, 86, 118, 128, 138, 139, 134, 135]

    static func of(_ sps: [UInt8]) throws -> (width: Int, height: Int) {
        func check(_ condition: Bool) throws { if !condition { throw ProtocolError("sps") } }
        try check(sps.count >= 5)
        var bits = SpsBits(sps, skipBytes: 4)
        _ = try bits.ue()
        var chroma = 1
        if withChroma.contains(sps[1]) {
            chroma = try bits.ue()
            try check((0...3).contains(chroma))
            if chroma == 3 { bits.skip(1) }
            for _ in 0..<2 { _ = try bits.ue() }
            bits.skip(1)
            if try bits.flag() {
                for i in 0..<(chroma == 3 ? 12 : 8) where try bits.flag() { try scalingList(&bits, size: i < 6 ? 16 : 64) }
            }
        }
        _ = try bits.ue()
        switch try bits.ue() {
        case 0: _ = try bits.ue()
        case 1:
            bits.skip(1)
            for _ in 0..<2 { _ = try bits.se() }
            let count = try bits.ue()
            try check((0...255).contains(count))
            for _ in 0..<count { _ = try bits.se() }
        default: break
        }
        _ = try bits.ue()
        bits.skip(1)
        let widthBlocks = try bits.ue() + 1
        let heightUnits = try bits.ue() + 1
        try check((1...1_024).contains(widthBlocks) && (1...1_024).contains(heightUnits))
        let frameOnly = try bits.bits(1)
        if frameOnly == 0 { bits.skip(1) }
        bits.skip(1)
        var crop = [0, 0, 0, 0]
        if try bits.flag() {
            for i in 0..<4 { crop[i] = try bits.ue() }
        }
        try check(crop.allSatisfy { (0...4_096).contains($0) })
        let cropX = chroma == 1 || chroma == 2 ? 2 : 1
        let cropY = (chroma == 1 ? 2 : 1) * (2 - frameOnly)
        let width = widthBlocks * 16 - (crop[0] + crop[1]) * cropX
        let height = heightUnits * 16 * (2 - frameOnly) - (crop[2] + crop[3]) * cropY
        try check(width > 0 && height > 0)
        return (width, height)
    }

    private static func scalingList(_ bits: inout SpsBits, size: Int) throws {
        var (last, next) = (8, 8)
        for _ in 0..<size {
            if next != 0 { next = (last + (try bits.se()) + 256) % 256 }
            if next < 0 { throw ProtocolError("sps") }
            if next != 0 { last = next }
        }
    }
}
