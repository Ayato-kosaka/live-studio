import Foundation
import LiveCoreTesting
import Testing

@testable import LiveCore

@Suite("リモコン")
struct CompanionTests {
    private func text(_ name: String) throws -> Data {
        try Data(contentsOf: TestData.root.appendingPathComponent("companion/\(name).json"))
    }

    @Test func 頼みは全部の種類が_両OSで同じ形で行き来する() throws {
        let data = try text("commands")
        let commands = try LiveCasterJSON.decode([CompanionCommand].self, from: data)
        let written = try LiveCasterJSON.encode(commands)
        #expect(try LiveCasterJSON.decode(JSONValue.self, from: written) == LiveCasterJSON.decode(JSONValue.self, from: data))
        let kinds = Set(commands.map { command in
            switch command {
            case .micMuted: 0
            case .cameraOff: 1
            case .frontCamera: 2
            case .zoom: 3
            case .exposure: 4
            case .torch: 5
            case .switchScene: 6
            case .showLayer: 7
            case .unpinComment: 8
            case .bgmVolume: 9
            case .react: 10
            case .record: 11
            case .endLive: 12
            }
        })
        #expect(kinds == Set(0...12))
    }

    @Test func 様子は_両OSで同じ形で行き来する() throws {
        let data = try text("status")
        let written = try LiveCasterJSON.encode(LiveCasterJSON.decode(CompanionStatus.self, from: data))
        #expect(try LiveCasterJSON.decode(JSONValue.self, from: written) == LiveCasterJSON.decode(JSONValue.self, from: data))
    }

    @Test func 熱が上がるほど止めるものが増え_危険な熱では1つも残らない() {
        func allowed(_ level: ThermalLevel) -> [OptionalLoad] { OptionalLoad.allCases.filter(level.allows) }
        #expect(allowed(.warm) == OptionalLoad.allCases)
        #expect(allowed(.hot) == [.playlist, .noiseReduction])
        #expect(allowed(.critical).isEmpty)
    }
}
