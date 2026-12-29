#if !canImport(XCTest)
import Foundation

private enum CoreTestState {
    static var failures = 0
    static var assertions = 0

    static func fail(_ message: String, file: StaticString, line: UInt) {
        failures += 1
        FileHandle.standardError.write(Data("FAIL \(file):\(line): \(message)\n".utf8))
    }
}

class XCTestCase {
    private var teardownBlocks: [() throws -> Void] = []

    required init() {}

    func addTeardownBlock(_ block: @escaping () throws -> Void) {
        teardownBlocks.append(block)
    }

    fileprivate func runTeardowns() {
        for block in teardownBlocks.reversed() {
            do { try block() }
            catch { CoreTestState.fail("teardown threw \(error)", file: #filePath, line: #line) }
        }
        teardownBlocks.removeAll()
    }
}

private struct XCTUnwrapFailure: Error {}

func XCTUnwrap<T>(_ value: @autoclosure () throws -> T?,
                  _ message: @autoclosure () -> String = "",
                  file: StaticString = #filePath, line: UInt = #line) throws -> T {
    CoreTestState.assertions += 1
    if let result = try value() { return result }
    CoreTestState.fail(message().isEmpty ? "XCTUnwrap found nil" : message(), file: file, line: line)
    throw XCTUnwrapFailure()
}

func XCTAssertTrue(_ expression: @autoclosure () throws -> Bool,
                   _ message: @autoclosure () -> String = "",
                   file: StaticString = #filePath, line: UInt = #line) {
    CoreTestState.assertions += 1
    do {
        if try !expression() {
            CoreTestState.fail(message().isEmpty ? "expected true" : message(), file: file, line: line)
        }
    } catch { CoreTestState.fail("assertion threw \(error)", file: file, line: line) }
}

func XCTAssertFalse(_ expression: @autoclosure () throws -> Bool,
                    _ message: @autoclosure () -> String = "",
                    file: StaticString = #filePath, line: UInt = #line) {
    XCTAssertTrue(try !expression(), message(), file: file, line: line)
}

func XCTAssertNil<T>(_ expression: @autoclosure () throws -> T?,
                     _ message: @autoclosure () -> String = "",
                     file: StaticString = #filePath, line: UInt = #line) {
    CoreTestState.assertions += 1
    do {
        if try expression() != nil {
            CoreTestState.fail(message().isEmpty ? "expected nil" : message(), file: file, line: line)
        }
    } catch { CoreTestState.fail("assertion threw \(error)", file: file, line: line) }
}

func XCTAssertNotNil<T>(_ expression: @autoclosure () throws -> T?,
                        _ message: @autoclosure () -> String = "",
                        file: StaticString = #filePath, line: UInt = #line) {
    CoreTestState.assertions += 1
    do {
        if try expression() == nil {
            CoreTestState.fail(message().isEmpty ? "expected non-nil" : message(), file: file, line: line)
        }
    } catch { CoreTestState.fail("assertion threw \(error)", file: file, line: line) }
}

func XCTAssertEqual<T: Equatable>(_ lhs: @autoclosure () throws -> T,
                                  _ rhs: @autoclosure () throws -> T,
                                  _ message: @autoclosure () -> String = "",
                                  file: StaticString = #filePath, line: UInt = #line) {
    CoreTestState.assertions += 1
    do {
        let left = try lhs()
        let right = try rhs()
        if left != right {
            let detail = message().isEmpty ? "\(left) is not equal to \(right)" : message()
            CoreTestState.fail(detail, file: file, line: line)
        }
    } catch { CoreTestState.fail("assertion threw \(error)", file: file, line: line) }
}

func XCTAssertNotEqual<T: Equatable>(_ lhs: @autoclosure () throws -> T,
                                     _ rhs: @autoclosure () throws -> T,
                                     _ message: @autoclosure () -> String = "",
                                     file: StaticString = #filePath, line: UInt = #line) {
    CoreTestState.assertions += 1
    do {
        if try lhs() == rhs() {
            CoreTestState.fail(message().isEmpty ? "values are equal" : message(), file: file, line: line)
        }
    } catch { CoreTestState.fail("assertion threw \(error)", file: file, line: line) }
}

func XCTAssertNoThrow<T>(_ expression: @autoclosure () throws -> T,
                         _ message: @autoclosure () -> String = "",
                         file: StaticString = #filePath, line: UInt = #line) {
    CoreTestState.assertions += 1
    do { _ = try expression() }
    catch {
        CoreTestState.fail(message().isEmpty ? "unexpected error: \(error)" : message(),
                           file: file, line: line)
    }
}

func XCTAssertThrowsError<T>(_ expression: @autoclosure () throws -> T,
                             _ message: @autoclosure () -> String = "",
                             file: StaticString = #filePath, line: UInt = #line,
                             _ errorHandler: (Error) -> Void = { _ in }) {
    CoreTestState.assertions += 1
    do {
        _ = try expression()
        CoreTestState.fail(message().isEmpty ? "expected an error" : message(), file: file, line: line)
    } catch { errorHandler(error) }
}

enum CoreTestRunner {
    static func run(_ name: String, on testCase: XCTestCase, _ body: () throws -> Void) {
        let failuresBefore = CoreTestState.failures
        do { try body() }
        catch { CoreTestState.fail("uncaught error: \(error)", file: #filePath, line: #line) }
        testCase.runTeardowns()
        print(CoreTestState.failures == failuresBefore ? "PASS \(name)" : "FAIL \(name)")
    }

    static func finish(testCount: Int) -> Never {
        print("Executed \(testCount) tests, \(CoreTestState.assertions) assertions, \(CoreTestState.failures) failures")
        exit(CoreTestState.failures == 0 ? 0 : 1)
    }
}
#endif
