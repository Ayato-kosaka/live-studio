import LiveCore
import Testing
@testable import LiveApp

/// 小窓の形・大きさ・位置（F-04）。Android の `InsetFramingTest` と同じことを確かめる。
struct InsetFramingTests {
    private func scene(_ orientation: Orientation) throws -> Scene { try Scene(id: "s", name: "場面", orientation: orientation).withPip(true) }

    private func isInside(_ frame: Frame) -> Bool {
        frame.x >= -0.001 && frame.y >= -0.001 && frame.x + frame.width <= 1.001 && frame.y + frame.height <= 1.001
    }

    private func near(_ a: Float, _ b: Float, _ gap: Float = 0.001) -> Bool { abs(a - b) <= gap }

    @Test(arguments: [Orientation.portrait, .landscape])
    func aNewPipIsTallAndEveryShapeIsRecognizedAgain(_ orientation: Orientation) throws {
        let scene = try scene(orientation)
        let pip = try #require(scene.pip)
        #expect(pip.shape(orientation) == .tall)
        for shape in PipShape.allCases {
            let shaped = pip.shaped(shape, orientation)
            #expect(shaped.shape(orientation) == shape && isInside(shaped.frame))
            // 保存の決まりに収まらない変更は、元のまま返る。
            #expect(scene.changingPip { $0.shaped(shape, orientation) }.pip == shaped)
        }
    }

    @Test(arguments: [Orientation.portrait, .landscape])
    func resizingKeepsTheShapeAndTheLimits(_ orientation: Orientation) throws {
        let frame = try #require(try scene(orientation).pip).frame
        for width: Float in [0.01, 0.15, 0.4, 5] {
            let sized = frame.pipSized(width, orientation)
            #expect((0.14...0.61).contains(sized.width) && sized.height <= 0.81 && isInside(sized))
            #expect(near(frame.width / frame.height, sized.width / sized.height, 0.01))
        }
        #expect(frame.pipSized(.nan, orientation) == frame)
    }

    @Test func movingStaysInsideAndSnapsToTheEdgeLine() {
        let frame = Frame(x: 0.4, y: 0.4, width: 0.3, height: 0.225)
        let corner = frame.pipMoved(9, 9)
        #expect(isInside(corner))
        let snapped = corner.pipSnapped(.portrait)
        // 画面の上で見た、右と下の空きが同じ。
        #expect(near(1 - snapped.x - snapped.width, pipMargin) && near(1 - snapped.y - snapped.height, pipMargin * 9 / 16))
        #expect(frame.pipSnapped(.portrait) == frame)
        #expect(near(frame.pipMoved(-9, 0).pipSnapped(.portrait).x, pipMargin))
    }

    /// 読み上げの「左上へ」などと、大きさを初めに戻す操作。
    @Test func theCornersAndTheFirstSizeAreReachable() throws {
        for orientation in [Orientation.portrait, .landscape] {
            let frame = try #require(scene(orientation).pip).frame
            for (left, top) in [(true, true), (false, true), (true, false), (false, false)] {
                let moved = frame.pipCornered(left: left, top: top, orientation)
                #expect(isInside(moved) && moved.pipSnapped(orientation) == moved && moved.width == frame.width)
                #expect((moved.x < 0.5 - moved.width / 2) == left && (moved.y < 0.5 - moved.height / 2) == top)
            }
            #expect(firstPipWidth(orientation) == frame.width)
        }
    }

    @Test func aLockedPipDoesNotMove() throws {
        var scene = try scene(.portrait)
        let id = try #require(scene.pip?.id)
        scene = scene.changing(id) { $0.locked = true }
        #expect(scene.changingPip { var pip = $0; pip.frame = .full; return pip } == scene)
    }
}
