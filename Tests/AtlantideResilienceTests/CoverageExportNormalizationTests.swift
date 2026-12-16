#if os(macOS)
import Foundation
import Testing

// Regression for main's "LCOV numbers must be nonnegative safe integers": scripts/clouseau-coverage.sh
// must hand the Clouseau gate only unsigned safe integers, with totals that agree with the records.
// The normalizer reads stdin and writes stdout only; no file, network or service is touched.
private func normalize(_ lcov: String) throws -> String {
    let script = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .appendingPathComponent("scripts/clouseau-coverage.sh")
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/bin/sh")
    process.arguments = [script.path, "--normalize"]
    let input = Pipe()
    let output = Pipe()
    process.standardInput = input
    process.standardOutput = output
    try process.run()
    input.fileHandleForWriting.write(Data(lcov.utf8))
    try input.fileHandleForWriting.close()
    let data = output.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    #expect(process.terminationStatus == 0)
    return String(decoding: data, as: UTF8.self)
}

private func lines(_ text: String) -> [String] {
    text.split(separator: "\n", omittingEmptySubsequences: true).map(String.init)
}

@Test func negativeWrappedAndFractionalCountsBecomeSafeIntegers() throws {
    let raw = """
    TN:
    SF:celesti/A.swift
    FN:3,foo
    FNDA:1,foo
    DA:1,5
    DA:2,-1
    DA:3,18446744073709551615
    DA:4,007
    DA:5,1.5
    DA:6,0
    BRDA:1,0,0,-
    BRDA:1,0,1,-3
    BRDA:2,0,0,4
    LF:99
    LH:-2
    BRF:x
    BRH:-1
    end_of_record

    """
    #expect(try lines(normalize(raw)) == [
        "SF:celesti/A.swift",
        "DA:1,5",
        "DA:2,0",
        "DA:3,9007199254740991",
        "DA:4,7",
        "DA:5,0",
        "DA:6,0",
        "BRDA:1,0,0,0",
        "BRDA:1,0,1,0",
        "BRDA:2,0,0,4",
        "LF:6",
        "LH:3",
        "BRF:3",
        "BRH:1",
        "end_of_record",
    ])
}

@Test func wellFormedRecordsAreUnchanged() throws {
    let report = """
    SF:celesti/A.swift
    DA:1,2
    DA:2,0
    LF:2
    LH:1
    BRF:0
    BRH:0
    end_of_record
    SF:celesti/B.swift
    DA:1,0
    LF:1
    LH:0
    BRF:0
    BRH:0
    end_of_record

    """
    #expect(try normalize(report) == report)
}

@Test func everyNumberStaysWithinTheGateSafeIntegerRange() throws {
    let raw = "SF:celesti/A.swift\nDA:12,99999999999999999999\nDA:13,9007199254740991\nend_of_record\n"
    for line in try lines(normalize(raw)) where line.hasPrefix("DA:") || line.hasPrefix("LF:") || line.hasPrefix("LH:") {
        let fields = line.split(separator: ":", maxSplits: 1)[1].split(separator: ",")
        for field in fields {
            let value = try #require(UInt64(field))
            #expect(value <= 9_007_199_254_740_991)
        }
    }
}
#endif
