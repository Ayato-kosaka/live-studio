import CoreImage
import Foundation
import LiveApp
import LiveCore
import Testing
import UIKit
@testable import LiveCaster

/// Apple の枠組みに触る部品。Linux では動かせないので、シミュレーターで確かめる。
struct PlatformTests {
    private struct Sample: Decodable {
        struct Message: Decodable {
            let plain: String
            let sealed: Data
        }

        let code: String
        let salt, secret, remoteKey: Data
        let iterations: Int
        let fromRemote: [Message]
    }

    /// OS の暗号が、Android と同じ見本の値になる。手順の全体は `ios/LiveApp` の試験が見ている。
    @Test func theCiphersMatchTheSharedSample() throws {
        final class Here {}
        let file = try #require(Bundle(for: Here.self).url(forResource: "handshake", withExtension: "json", subdirectory: "companion"))
        let sample = try JSONDecoder().decode(Sample.self, from: Data(contentsOf: file))
        let ciphers = SystemCiphers()
        #expect(ciphers.stretch(sample.code, salt: sample.salt, iterations: sample.iterations) == sample.secret)
        for (number, message) in sample.fromRemote.enumerated() {
            let nonce = Data(repeating: 0, count: 11) + [UInt8(number)]
            #expect(try ciphers.seal(Data(message.plain.utf8), key: sample.remoteKey, nonce: nonce) == message.sealed)
            #expect(try ciphers.open(message.sealed, key: sample.remoteKey, nonce: nonce) == Data(message.plain.utf8))
            #expect(throws: (any Error).self) { try ciphers.open(message.sealed, key: sample.secret, nonce: nonce) }
        }
    }

    @Test func theKeychainKeepsAndForgets() throws {
        let vault = KeychainVault(service: "app.livecaster.test-\(UUID().uuidString)")
        #expect(vault.read("key") == nil)
        #expect(vault.write(Data("1".utf8), name: "key"))
        #expect(vault.write(Data("2".utf8), name: "key"))
        #expect(vault.read("key") == Data("2".utf8))
        // 入れ直したあとの最初の起動では、前の持ち主の鍵を捨てる。2度目からは残す。
        let defaults = try #require(UserDefaults(suiteName: UUID().uuidString))
        vault.forgetIfReinstalled(defaults: defaults)
        #expect(vault.read("key") == nil)
        #expect(vault.write(Data("3".utf8), name: "key"))
        vault.forgetIfReinstalled(defaults: defaults)
        #expect(vault.read("key") == Data("3".utf8))
        vault.delete("key")
        #expect(vault.read("key") == nil)
    }

    @Test func theQrCodeCanBeRead() throws {
        let link = "https://example.com/配信?a=1"
        let picture = try #require(QrPicture.make(content: link, color: "#FF101418", background: "#FFFFFFFF"))
        #expect(picture.width == picture.height)
        let detector = try #require(CIDetector(ofType: CIDetectorTypeQRCode, context: nil))
        let found = detector.features(in: CIImage(cgImage: picture)).compactMap { ($0 as? CIQRCodeFeature)?.messageString }
        #expect(found == [link])
        #expect(QrPicture.make(content: "", color: "#FF000000", background: "#FFFFFFFF") == nil)
    }

    @Test func aPictureIsShrunkAndKeepsItsTransparency() async throws {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        func png(_ opaque: Bool) -> Data {
            format.opaque = opaque
            return UIGraphicsImageRenderer(size: CGSize(width: 3_000, height: 1_000), format: format).pngData { context in
                UIColor.red.setFill()
                context.fill(CGRect(x: 0, y: 0, width: 1_500, height: 1_000))
            }
        }
        let clear = try #require(await Pictures.importable(png(false), maxSide: 1_000))
        #expect(clear.fileExtension == "png")
        #expect(UIImage(data: clear.data)?.size == CGSize(width: 1_000, height: 333))
        let solid = try #require(await Pictures.importable(png(true), maxSide: 1_000))
        #expect(solid.fileExtension == "jpg")
        #expect(await Pictures.importable(Data("絵ではない".utf8), maxSide: 1_000) == nil)
        let thumbnail = try #require(await Pictures.thumbnail(png(true)))
        #expect(UIImage(data: thumbnail)?.size == CGSize(width: 1_280, height: 720))
        #expect(thumbnail.count <= 2_000_000)
    }

    /// 向きと色の並びを取り違えると、配信に逆さまや青い絵が出る。
    @Test func strokesAreDrawnTheRightWayUp() throws {
        let stroke = Stroke(points: [0.25, 0.25], color: "#FFFF0000", width: 0.2)
        let request = PictureRequest(layerId: "d", width: 200, height: 400, shortSide: 200, content: .strokes([stroke]))
        let picture = try #require(ScreenPainter().paint(request))
        func pixel(_ x: Int, _ y: Int) -> [UInt8] { Array(picture.bgra[(y * 200 + x) * 4..<(y * 200 + x) * 4 + 4]) }
        #expect(pixel(50, 100) == [0, 0, 255, 255])
        #expect(pixel(50, 300) == [0, 0, 0, 0])
        #expect(pixel(150, 100) == [0, 0, 0, 0])
    }
}
