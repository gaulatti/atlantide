#if os(macOS) || os(Linux)
import Foundation
import XCTest

/// Feeds lcov text to `scripts/clouseau-coverage.sh --normalize-counts` through pipes. No toolchain,
/// llvm-cov, profile data or file is involved: the input stands in for the llvm-cov export.
final class ClouseauCoverageScriptTests: XCTestCase {
    private func normalize(_ lcov: String) throws -> String {
        let script = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("scripts/clouseau-coverage.sh")
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = [script.path, "--normalize-counts"]
        let input = Pipe()
        let output = Pipe()
        process.standardInput = input
        process.standardOutput = output
        try process.run()
        input.fileHandleForWriting.write(Data(lcov.utf8))
        try input.fileHandleForWriting.close()
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        XCTAssertEqual(process.terminationStatus, 0)
        return String(decoding: data, as: UTF8.self)
    }

    /// The record main's report for 00630e9 carried (run 47737767305, StreamStallWatchdog.swift):
    /// llvm-cov printed a line count of -2 as 2^64 - 2.
    func testWrappedLineCountBecomesOneAndOtherRowsPassThrough() throws {
        let input = """
        SF:celesti/StreamStallWatchdog.swift
        FN:12,$s4main1fyyF
        FNDA:17,$s4main1fyyF
        FNF:1
        FNH:1
        DA:139,17
        DA:140,18446744073709551614
        DA:141,0
        LF:3
        LH:2
        BRF:0
        BRH:0
        end_of_record

        """
        XCTAssertEqual(try normalize(input), input.replacingOccurrences(
            of: "DA:140,18446744073709551614\n", with: "DA:140,1\n"))
    }

    func testOnlyCountsOfSixteenOrMoreDigitsAreRewritten() throws {
        let input = "DA:1,999999999999999\nDA:2,1000000000000000\nDA:3,9007199254740992\nDA:4,0\n"
        XCTAssertEqual(try normalize(input), "DA:1,999999999999999\nDA:2,1\nDA:3,1\nDA:4,0\n")
    }

    func testTrailingFieldsAreKept() throws {
        XCTAssertEqual(try normalize("DA:7,18446744073709551615,abc\n"), "DA:7,1,abc\n")
    }

    /// A count that is not a plain number is not a wrapped counter; it stays for the gate to reject.
    func testMalformedCountsAreLeftForTheGate() throws {
        let input = "DA:1,-2\nDA:2,12345678901234567x\nDA:3\nLF:-1\n"
        XCTAssertEqual(try normalize(input), input)
    }
}
#endif
