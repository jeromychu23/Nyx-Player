import CoreGraphics
#if canImport(XCTest)
import XCTest
#endif
@testable import NyxPlayer

final class ScrollGestureTests: XCTestCase {
    private let geometry = DisplayGeometry(surface: CGSize(width: 800, height: 600),
                                           guest: CGSize(width: 1600, height: 900))

    func testPreciseScroll() {
        var gesture = ScrollGesture()
        let tiny = CGSize(width: 0, height: 0.25)
        for _ in 0..<8 {
            XCTAssertTrue(gesture.move(anchor: (800, 450), delta: tiny, precise: true, geometry: geometry).isEmpty)
        }
        XCTAssertTrue(gesture.finish().isEmpty)
        let swipe = gesture.move(anchor: (800, 450), delta: CGSize(width: 0, height: -12),
                                 precise: true, geometry: geometry)
        XCTAssertEqual(swipe, [TouchCommand(id: 0, x: 800, y: 450, down: true),
                               TouchCommand(id: 0, x: 800, y: 360, down: true)])
        for _ in 0..<4 {
            _ = gesture.move(anchor: (801, 450), delta: tiny, precise: true, geometry: geometry)
        }
        XCTAssertEqual(gesture.finish(), [TouchCommand(id: 0, x: 800, y: 362, down: false)])
        XCTAssertTrue(gesture.finish().isEmpty)

        let horizontal = gesture.move(anchor: (800, 450), delta: CGSize(width: 12, height: 0),
                                      precise: true, geometry: geometry)
        XCTAssertEqual(horizontal.last, TouchCommand(id: 0, x: 890, y: 450, down: true))
        _ = gesture.finish()
        let diagonal = gesture.move(anchor: (80, 120), delta: CGSize(width: -0.5, height: -16),
                                    precise: true, geometry: geometry)
        XCTAssertEqual(diagonal.first, TouchCommand(id: 0, x: 80, y: 120, down: true))
        XCTAssertEqual(diagonal.last, TouchCommand(id: 0, x: 77, y: 30, down: true))
    }

    func testWheelScroll() throws {
        var gesture = ScrollGesture()
        let down = gesture.move(anchor: (400, 300), delta: CGSize(width: 0, height: 1),
                                precise: false, geometry: geometry, dpi: 320)
        XCTAssertEqual(down.first, TouchCommand(id: 0, x: 400, y: 300, down: true))
        XCTAssertEqual(down.count, 2)
        XCTAssertTrue(zip(down, down.dropFirst()).allSatisfy { $0.y < $1.y })
        XCTAssertTrue(down.allSatisfy { $0.down && $0.id == 0 && $0.x == 400 })
        let last = try XCTUnwrap(down.last)
        XCTAssertTrue(last.y > 316)
        let reverse = gesture.move(anchor: (400, 300), delta: CGSize(width: 0, height: -1),
                                   precise: false, geometry: geometry, dpi: 320)
        XCTAssertTrue(reverse.allSatisfy { $0.down && $0.y < last.y })
        XCTAssertEqual(gesture.finish(), [TouchCommand(id: 0, x: 400, y: 300, down: false)])
    }

    func testScrollEdges() {
        let portrait = DisplayGeometry(surface: CGSize(width: 450, height: 800),
                                       guest: CGSize(width: 900, height: 1600))
        var gesture = ScrollGesture()
        var commands = [TouchCommand]()
        for _ in 0..<30 {
            commands += gesture.move(anchor: (400, 1599), delta: CGSize(width: 0, height: 40),
                                     precise: true, geometry: portrait)
        }
        commands += gesture.finish()
        XCTAssertTrue(commands.allSatisfy { $0.x == 400 && (0..<1600).contains($0.y) })
        XCTAssertTrue(commands.filter { !$0.down }.count > 1)
        XCTAssertEqual(commands.last?.down, false)
        var start: Int?
        for command in commands {
            if command.down {
                if start == nil { start = command.y }
            } else {
                XCTAssertTrue(command.y - (start ?? command.y) > 18)
                start = nil
            }
        }
    }
}
