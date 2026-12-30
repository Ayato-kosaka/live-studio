import LiveCore
import Testing
@testable import LiveStream

@Suite struct ContractTests {
    private let key = Secret("abcd-1234-secret")

    @Test func 送り先は_鍵もURLの後ろも文字にしない() throws {
        let target = try PublishTarget(url: "rtmps://a.example/live2/abcd-1234-secret", streamKey: key)
        for text in ["\(target)", String(reflecting: target), String(describing: Mirror(reflecting: target).children.map { "\($0)" })] {
            #expect(!text.contains("secret"))
        }
        #expect("\(target)".contains("a.example"))
    }

    @Test func 送り先と間隔の約束を破れない() {
        #expect { try PublishTarget(url: "https://a.example/abcd-1234-secret", streamKey: key) } throws: { !"\($0)".contains("secret") }
        #expect(throws: ContractError.self) { try PublishTarget(streamKey: Secret(" \n")) }
        #expect(throws: ContractError.self) { try ReconnectPolicy(giveUpAfterMs: 60_000) }
        #expect(throws: ContractError.self) { try ReconnectPolicy(initialDelayMs: 2_000, maxDelayMs: 1_000) }
    }
}
