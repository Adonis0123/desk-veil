import Foundation

struct ExpectationFailure: Error {
    let message: String
    let line: UInt
}

func expect(_ condition: @autoclosure () throws -> Bool, _ message: String = "expectation failed", line: UInt = #line) throws {
    guard try condition() else { throw ExpectationFailure(message: message, line: line) }
}

func expectEqual<T: Equatable>(_ actual: T, _ expected: T, line: UInt = #line) throws {
    guard actual == expected else {
        throw ExpectationFailure(message: "got \(actual), expected \(expected)", line: line)
    }
}

func expectThrows<E: Error & Equatable>(_ expected: E, line: UInt = #line, _ body: () throws -> Void) throws {
    do {
        try body()
    } catch let error as E {
        guard error == expected else {
            throw ExpectationFailure(message: "threw \(error), expected \(expected)", line: line)
        }
        return
    }
    throw ExpectationFailure(message: "did not throw \(expected)", line: line)
}

typealias TestCase = (name: String, body: @Sendable () throws -> Void)

func temporaryDirectory() -> URL {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("deskveil-tests-\(UUID().uuidString)")
    try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

extension Optional {
    func unwrapped(line: UInt = #line) throws -> Wrapped {
        guard let self else { throw ExpectationFailure(message: "unexpected nil", line: line) }
        return self
    }
}
