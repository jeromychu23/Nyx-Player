import Foundation
#if canImport(XCTest)
import XCTest
#endif
@testable import NyxPlayer

final class GuestTextInputTests: XCTestCase {
    func testCompositionAndCancellation() {
        var input = GuestTextInput()
        XCTAssertEqual(input.markedRange.location, NSNotFound)
        input.mark("ㄓㄨ", selection: NSRange(location: 2, length: 0))
        XCTAssertEqual(input.marked, "ㄓㄨ")
        input.mark("注音😊", selection: NSRange(location: 2, length: 20))
        XCTAssertEqual(input.markedRange, NSRange(location: 0, length: 4))
        XCTAssertEqual(input.selection, NSRange(location: 2, length: 2))
        input.mark("字", selection: NSRange(location: NSNotFound, length: 0))
        XCTAssertEqual(input.selection, NSRange(location: 1, length: 0))
        input.clear()
        XCTAssertEqual(input.markedRange.location, NSNotFound)
        XCTAssertEqual(input.selection, NSRange(location: 0, length: 0))
    }

    func testCommitAndFocus() {
        var input = GuestTextInput()
        input.mark("草稿", selection: NSRange(location: 0, length: 0))
        XCTAssertEqual(input.commit("繁體中文😊", focused: false), .ignore)
        XCTAssertTrue(input.marked.isEmpty)
        XCTAssertEqual(input.commit("", focused: true), .ignore)
        XCTAssertEqual(input.commit("abc", focused: true), .text("abc"))
        input.mark("ㄨ", selection: NSRange(location: 1, length: 0))
        XCTAssertEqual(input.commit("我們😊", focused: true), .paste("我們😊"))
        XCTAssertTrue(input.marked.isEmpty)
        let limit = String(repeating: "😊", count: 4096)
        XCTAssertEqual(input.commit(limit, focused: true), .paste(limit))
        XCTAssertEqual(input.commit(limit + "x", focused: true), .tooLong)
    }

    func testRouting() {
        var input = GuestTextInput()
        XCTAssertFalse(input.shouldInterpret("w", inputMethod: false, shortcut: false))
        XCTAssertTrue(input.shouldInterpret("w", inputMethod: true, shortcut: false))
        XCTAssertFalse(input.shouldInterpret("v", inputMethod: true, shortcut: true))
        XCTAssertTrue(input.shouldInterpret("字", inputMethod: false, shortcut: false))
        XCTAssertFalse(input.shouldInterpret("\r", inputMethod: true, shortcut: false))
        XCTAssertFalse(input.shouldInterpret("\u{f700}", inputMethod: true, shortcut: false))
        input.mark("候選", selection: NSRange(location: 0, length: 2))
        XCTAssertTrue(input.shouldInterpret("\r", inputMethod: true, shortcut: false))
        XCTAssertTrue(input.shouldInterpret("\u{f700}", inputMethod: true, shortcut: false))
    }
}
