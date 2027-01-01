import AppKit
#if canImport(XCTest)
import XCTest
#endif
@testable import NyxPlayer

final class ScrollInputTests: XCTestCase {
    private let geometry = DisplayGeometry(surface: CGSize(width: 360, height: 640),
                                           guest: CGSize(width: 720, height: 1280))
    private let center = CGPoint(x: 180, y: 370)

    private func event(_ dy: Int32, unit: CGScrollEventUnit = .pixel,
                       phase: CGScrollPhase? = nil, momentum: Bool = false) throws -> NSEvent {
        let cg = try XCTUnwrap(CGEvent(scrollWheelEvent2Source: nil, units: unit, wheelCount: 1,
                                      wheel1: dy, wheel2: 0, wheel3: 0))
        if let phase { cg.setIntegerValueField(.scrollWheelEventScrollPhase, value: Int64(phase.rawValue)) }
        cg.flags = []
        if momentum {
            cg.setIntegerValueField(.scrollWheelEventMomentumPhase, value: Int64(CGMomentumScrollPhase.begin.rawValue))
        }
        return try XCTUnwrap(NSEvent(cgEvent: cg))
    }

    @MainActor
    func testScrollOnset() throws {
        var output = [TouchCommand]()
        let input = ScrollInput { output.append($0) }
        for _ in 0..<3 {
            input.handle(try event(-3, phase: .began), at: center, geometry: geometry, dpi: 320)
            input.handle(try event(0, phase: .ended), at: center, geometry: geometry, dpi: 320)
        }
        XCTAssertTrue(output.isEmpty)
        input.handle(try event(-10, phase: .began), at: center, geometry: geometry, dpi: 320)
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.08))
        XCTAssertEqual(output.prefix(2).map(\.y), [740, 714])
        input.cancel()
        XCTAssertEqual(output.filter { !$0.down }.count, 1)
    }

    @MainActor
    func testShortScrollAcrossFrames() throws {
        let size = CGSize(width: 1600, height: 900)
        let display = DisplayGeometry(surface: size, guest: size)
        for unit in [CGScrollEventUnit.pixel, .line] {
            var samples = [(TimeInterval, TouchCommand)]()
            let input = ScrollInput { samples.append((ProcessInfo.processInfo.systemUptime, $0)) }
            let scroll = try event(unit == .pixel ? 16 : 1, unit: unit,
                                   phase: unit == .pixel ? .ended : nil)
            input.handle(scroll, at: CGPoint(x: 842, y: 450), geometry: display, dpi: 225)
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.25))
            let down = samples.filter { $0.1.down }
            let first = try XCTUnwrap(down.first)
            let initialFrame = try XCTUnwrap(down.last { $0.0 - first.0 < 1.0 / 60 })
            let laterFrame = try XCTUnwrap(down.last { $0.0 - first.0 >= 1.0 / 30 })
            XCTAssertTrue(laterFrame.1.y - initialFrame.1.y >= 30)
            XCTAssertEqual(samples.filter { !$0.1.down }.count, 1)
            XCTAssertEqual(samples.last?.1.down, false)
        }
    }

    @MainActor
    func testTrackpadPhases() throws {
        var output = [TouchCommand]()
        let input = ScrollInput { output.append($0) }
        for phase in [CGScrollPhase.began, .changed, .changed, .changed] {
            input.handle(try event(-4, phase: phase), at: center, geometry: geometry, dpi: 320)
        }
        input.handle(try event(0, phase: .ended), at: center, geometry: geometry, dpi: 320)
        XCTAssertEqual(output.map(\.down), [true, true])
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.25))
        XCTAssertEqual(output, [TouchCommand(id: 0, x: 360, y: 740, down: true),
                                TouchCommand(id: 0, x: 360, y: 714, down: true),
                                TouchCommand(id: 0, x: 360, y: 668, down: true),
                                TouchCommand(id: 0, x: 360, y: 660, down: true),
                                TouchCommand(id: 0, x: 360, y: 660, down: false)])
        input.handle(try event(-40, momentum: true), at: center, geometry: geometry, dpi: 320)
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.2))
        XCTAssertEqual(output.count, 5)
    }

    @MainActor
    func testWheelPacingAndRelease() throws {
        var output = [TouchCommand]()
        var times = [TimeInterval]()
        let input = ScrollInput {
            output.append($0)
            times.append(ProcessInfo.processInfo.systemUptime)
        }
        input.handle(try event(-1, unit: .line), at: center, geometry: geometry, dpi: 320)
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.25))
        XCTAssertEqual(output.map(\.y), [740, 709, 654, 644, 644])
        XCTAssertEqual(output.map(\.down), [true, true, true, true, false])
        if times.count == 5 {
            XCTAssertTrue(times[3] - times[1] >= 0.02)
        }
    }

    @MainActor
    func testInterruptedScroll() throws {
        var output = [TouchCommand]()
        let input = ScrollInput { output.append($0) }
        input.handle(try event(40), at: center, geometry: geometry, dpi: 320)
        input.cancel()
        input.handle(try event(40), at: CGPoint(x: -10, y: 0), geometry: geometry, dpi: 320)
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.04))
        XCTAssertTrue(output.isEmpty)
        input.handle(try event(-20, phase: .began), at: center, geometry: geometry, dpi: 320)
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.04))
        XCTAssertEqual(output.last?.down, true)
        input.handle(try event(0, phase: .cancelled), at: center, geometry: geometry, dpi: 320)
        input.cancel()
        XCTAssertEqual(output.filter { !$0.down }.count, 1)
        XCTAssertEqual(output.last?.down, false)
    }
}
