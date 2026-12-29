import Foundation
import XCTest

final class FerroDiskMcpServerTests: XCTestCase {
    private static let expectedTools: Set<String> = [
        "ferro_get_dossier",
        "ferro_drill_directory",
        "ferro_scan_dev_footprints",
        "ferro_search_large_files",
        "ferro_check_apfs_snapshots",
    ]

    private func locateMcpBinary() throws -> URL {
        let testFile = URL(fileURLWithPath: #filePath)
        let pkgRoot = testFile
            .deletingLastPathComponent() // FerroDiskAcpTests
            .deletingLastPathComponent() // Tests
            .deletingLastPathComponent() // macos-swiftui
        let fm = FileManager.default
        let candidates = [
            pkgRoot.appendingPathComponent(".build/debug/ferrodisk-mcp"),
            pkgRoot.appendingPathComponent(".build/arm64-apple-macosx/debug/ferrodisk-mcp"),
            pkgRoot.appendingPathComponent(".build/out/Products/Debug/ferrodisk-mcp"),
            pkgRoot.appendingPathComponent(".build/release/ferrodisk-mcp"),
        ]
        for url in candidates where fm.isExecutableFile(atPath: url.path) {
            return url
        }
        throw XCTSkip("ferrodisk-mcp binary not found — build with `swift build` before running MCP integration tests.")
    }

    private func writeMessage(_ object: [String: Any], to handle: FileHandle) throws {
        var data = try JSONSerialization.data(withJSONObject: object, options: [])
        data.append(0x0A)
        try handle.write(contentsOf: data)
    }

    func testInitializeListFiveReadOnlyToolsCallAndCleanEOF() throws {
        let binary = try locateMcpBinary()
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("ferro_mcp_test_\(UUID().uuidString)", isDirectory: true)
        let rustProj = tempDir.appendingPathComponent("demo-rust", isDirectory: true)
        try FileManager.default.createDirectory(at: rustProj.appendingPathComponent("target/debug"), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        try Data("name = \"demo\"\n".utf8).write(to: rustProj.appendingPathComponent("Cargo.toml"))
        try Data(repeating: 0x55, count: 120_000).write(to: rustProj.appendingPathComponent("target/debug/bin"))

        let proc = Process()
        let inPipe = Pipe()
        let outPipe = Pipe()
        let errPipe = Pipe()
        proc.executableURL = binary
        proc.standardInput = inPipe
        proc.standardOutput = outPipe
        proc.standardError = errPipe
        try proc.run()

        let inHandle = inPipe.fileHandleForWriting
        try writeMessage([
            "jsonrpc": "2.0",
            "id": 1,
            "method": "initialize",
            "params": [
                "protocolVersion": "2024-11-05",
                "capabilities": [String: Any](),
                "clientInfo": ["name": "FerroDiskAcpTests", "version": "0.3.0"],
            ],
        ], to: inHandle)
        try writeMessage([
            "jsonrpc": "2.0",
            "method": "notifications/initialized",
        ], to: inHandle)
        try writeMessage([
            "jsonrpc": "2.0",
            "id": 2,
            "method": "ping",
        ], to: inHandle)
        try writeMessage([
            "jsonrpc": "2.0",
            "id": 3,
            "method": "tools/list",
        ], to: inHandle)
        try writeMessage([
            "jsonrpc": "2.0",
            "id": 4,
            "method": "tools/call",
            "params": [
                "name": "ferro_drill_directory",
                "arguments": ["path": tempDir.path, "max_entries": 10],
            ],
        ], to: inHandle)
        try writeMessage([
            "jsonrpc": "2.0",
            "id": 5,
            "method": "tools/call",
            "params": [
                "name": "ferro_scan_dev_footprints",
                "arguments": ["extra_roots": [tempDir.path], "min_mb": 0, "max_seconds": 5.0],
            ],
        ], to: inHandle)
        try writeMessage([
            "jsonrpc": "2.0",
            "id": 6,
            "method": "tools/call",
            "params": [
                "name": "ferro_get_dossier",
                "arguments": [String: Any](),
            ],
        ], to: inHandle)
        try inHandle.close()

        let stdoutData = outPipe.fileHandleForReading.readDataToEndOfFile()
        proc.waitUntilExit()
        XCTAssertEqual(proc.terminationStatus, 0, "ferrodisk-mcp should exit 0 cleanly on EOF")

        let lines = String(decoding: stdoutData, as: UTF8.self)
            .split(separator: "\n", omittingEmptySubsequences: true)
        var byId: [Int: [String: Any]] = [:]
        for line in lines {
            if let data = line.data(using: .utf8),
               let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
               let id = obj["id"] as? Int {
                byId[id] = obj
            }
        }

        // 1. initialize
        let initRes = byId[1]?["result"] as? [String: Any]
        XCTAssertEqual(initRes?["protocolVersion"] as? String, "2024-11-05")
        let serverInfo = initRes?["serverInfo"] as? [String: Any]
        XCTAssertEqual(serverInfo?["name"] as? String, "ferrodisk-mcp")

        // 2. ping
        XCTAssertNotNil(byId[2]?["result"])

        // 3. tools/list — strictly 5 read-only tools, zero mutation tools
        let tools = (byId[3]?["result"] as? [String: Any])?["tools"] as? [[String: Any]] ?? []
        let names = Set(tools.compactMap { $0["name"] as? String })
        XCTAssertEqual(tools.count, 5)
        XCTAssertEqual(names, Self.expectedTools)
        for tool in tools {
            let ann = tool["annotations"] as? [String: Any]
            XCTAssertEqual(ann?["readOnlyHint"] as? Bool, true)
            XCTAssertEqual(ann?["destructiveHint"] as? Bool, false)
        }

        // 4. ferro_drill_directory
        let drillRes = byId[4]?["result"] as? [String: Any]
        XCTAssertEqual(drillRes?["isError"] as? Bool, false)
        let drillText = ((drillRes?["content"] as? [[String: Any]])?.first?["text"] as? String) ?? ""
        XCTAssertTrue(drillText.contains("demo-rust"))

        // 5. ferro_scan_dev_footprints
        let devRes = byId[5]?["result"] as? [String: Any]
        XCTAssertEqual(devRes?["isError"] as? Bool, false)
        let devText = ((devRes?["content"] as? [[String: Any]])?.first?["text"] as? String) ?? ""
        XCTAssertTrue(devText.contains("target"))

        // 6. ferro_get_dossier
        let dossierRes = byId[6]?["result"] as? [String: Any]
        XCTAssertEqual(dossierRes?["isError"] as? Bool, false)
        let dossierText = ((dossierRes?["content"] as? [[String: Any]])?.first?["text"] as? String) ?? ""
        XCTAssertTrue(dossierText.contains("volume"))
    }
}
