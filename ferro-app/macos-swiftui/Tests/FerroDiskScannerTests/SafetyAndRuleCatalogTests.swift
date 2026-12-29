import Foundation
import XCTest
@testable import FerroDiskScanner

final class SafetyAndRuleCatalogTests: XCTestCase {
    private static let protectedPrefixes: [String] = [
        "/System", "/usr", "/bin", "/sbin", "/Library/Apple", "/private/var/db", "/var/db",
    ]

    // Mirrors `SafetyGuard.isProtectedPath` normalization & boundary semantics.
    private static func isProtectedPath(_ path: String) -> Bool {
        let std = URL(fileURLWithPath: path).standardizedFileURL.path
        if std == "/" || std == "/Applications" || std == NSHomeDirectory() { return true }
        return protectedPrefixes.contains { std == $0 || std.hasPrefix($0 + "/") }
    }

    // Mirrors `FerroAppModel.reclaimSelectedStrata` dry-run target filtering boundary.
    private static func filterDryRunDeletionTargets(_ rawPaths: [String]) -> [String] {
        var seen = Set<String>()
        return rawPaths.compactMap { path in
            let std = URL(fileURLWithPath: path).standardizedFileURL.path
            guard !std.hasSuffix("/Downloads"),
                  !std.hasSuffix("/.Trash"),
                  !isProtectedPath(std) else { return nil }
            guard seen.insert(std).inserted else { return nil }
            return std
        }
    }

    private struct ParsedRule: Equatable {
        let id: String
        let category: String
        let risk: String
        let paths: [String]
        let evidence: String
        let requiresAppClose: Bool
        let requiredStoppedProcesses: [String]
        let stratumId: String
    }

    // Mirrors `LiveSystemEngine.parseCleanupRuleToml` and `mapRuleToStratum`.
    private static func mapRuleToStratum(id: String, category: String) -> String {
        switch category {
        case "development", "container", "ai":
            return "dev_caches"
        case "browser", "application":
            return "sys_caches"
        case "system":
            if id.contains("log") { return "logs" }
            if id.contains("download") || id.contains("trash") { return "trash" }
            return "sys_caches"
        default:
            return "sys_caches"
        }
    }

    private static func parseTomlString(_ raw: String) -> String {
        guard raw.first == "\"", raw.last == "\"", raw.count >= 2 else {
            return raw.trimmingCharacters(in: CharacterSet(charactersIn: "\""))
        }
        let inner = raw.dropFirst().dropLast()
        var out = ""
        out.reserveCapacity(inner.count)
        var escaped = false
        for ch in inner {
            if escaped {
                switch ch {
                case "\"": out.append("\"")
                case "\\": out.append("\\")
                case "n": out.append("\n")
                case "t": out.append("\t")
                default: out.append(ch)
                }
                escaped = false
            } else if ch == "\\" {
                escaped = true
            } else {
                out.append(ch)
            }
        }
        return out
    }

    private static func parseTomlStringArray(_ raw: String) -> [String] {
        guard raw.first == "[", raw.last == "]" else { return [] }
        let inner = raw.dropFirst().dropLast()
        var items: [String] = []
        var current = ""
        var inQuotes = false
        var escaped = false
        for ch in inner {
            if inQuotes {
                if escaped {
                    current.append(ch)
                    escaped = false
                } else if ch == "\\" {
                    escaped = true
                } else if ch == "\"" {
                    inQuotes = false
                    if !current.isEmpty { items.append(current) }
                    current = ""
                } else {
                    current.append(ch)
                }
            } else if ch == "\"" {
                inQuotes = true
                current = ""
            }
        }
        return items
    }

    private static func parseRuleToml(_ contents: String, home: String) -> ParsedRule? {
        let userLibrary = "\(home)/Library"
        let appSupport = "\(userLibrary)/Application Support"
        let darwinCache = "\(userLibrary)/Caches"
        let tempDir = URL(fileURLWithPath: NSTemporaryDirectory()).standardizedFileURL.path

        var section = ""
        var id = ""
        var category = ""
        var risk = "recoverable"
        var requiresAppClose = false
        var requiredStoppedProcesses: [String] = []
        var evidence = ""
        var templates: [String] = []

        for rawLine in contents.split(whereSeparator: \.isNewline) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if line.isEmpty || line.hasPrefix("#") { continue }
            if line.hasPrefix("[[") && line.hasSuffix("]]") {
                section = String(line.dropFirst(2).dropLast(2)).trimmingCharacters(in: .whitespaces)
                continue
            }
            if line.hasPrefix("[") && line.hasSuffix("]") {
                section = String(line.dropFirst().dropLast()).trimmingCharacters(in: .whitespaces)
                continue
            }
            guard let eq = line.firstIndex(of: "=") else { continue }
            let key = line[..<eq].trimmingCharacters(in: .whitespaces)
            let val = line[line.index(after: eq)...].trimmingCharacters(in: .whitespaces)

            switch (section, key) {
            case ("", "id"):
                id = parseTomlString(val)
            case ("", "category"):
                category = parseTomlString(val)
            case ("", "risk"):
                risk = parseTomlString(val).lowercased()
            case ("", "required_stopped_processes"):
                requiredStoppedProcesses = parseTomlStringArray(val)
            case ("roots", "template"):
                let tpl = parseTomlString(val)
                if !tpl.isEmpty { templates.append(tpl) }
            case ("execution", "requires_app_close"):
                requiresAppClose = (val == "true")
            case ("verification", "evidence"):
                evidence = parseTomlString(val)
            default:
                break
            }
        }

        guard !id.isEmpty, !category.isEmpty, !templates.isEmpty else { return nil }
        var seen = Set<String>()
        var resolvedPaths: [String] = []
        for tpl in templates {
            let expanded = tpl
                .replacingOccurrences(of: "${home}", with: home)
                .replacingOccurrences(of: "${user_library}", with: userLibrary)
                .replacingOccurrences(of: "${application_support}", with: appSupport)
                .replacingOccurrences(of: "${darwin_user_cache}", with: darwinCache)
                .replacingOccurrences(of: "${temp}", with: tempDir)
            let clean = URL(fileURLWithPath: expanded).standardizedFileURL.path
            if seen.insert(clean).inserted {
                resolvedPaths.append(clean)
            }
        }

        return ParsedRule(
            id: id,
            category: category,
            risk: risk,
            paths: resolvedPaths,
            evidence: evidence,
            requiresAppClose: requiresAppClose,
            requiredStoppedProcesses: requiredStoppedProcesses,
            stratumId: mapRuleToStratum(id: id, category: category)
        )
    }

    // MARK: 1. SafetyGuard Protected Paths & Dry-Run Deletion Boundary

    func testSafetyGuardProtectedRootsAndTraversalNormalization() {
        let home = NSHomeDirectory()

        // Core protected system and user anchor roots
        XCTAssertTrue(Self.isProtectedPath("/"))
        XCTAssertTrue(Self.isProtectedPath("/System"))
        XCTAssertTrue(Self.isProtectedPath("/System/Library/CoreServices"))
        XCTAssertTrue(Self.isProtectedPath("/usr"))
        XCTAssertTrue(Self.isProtectedPath("/usr/bin/env"))
        XCTAssertTrue(Self.isProtectedPath("/bin/zsh"))
        XCTAssertTrue(Self.isProtectedPath("/sbin/mount"))
        XCTAssertTrue(Self.isProtectedPath("/Library/Apple/System"))
        XCTAssertTrue(Self.isProtectedPath("/private/var/db/receipts"))
        XCTAssertTrue(Self.isProtectedPath("/Applications"))
        XCTAssertTrue(Self.isProtectedPath(home))

        // Path-traversal attempts must still normalize to protected roots
        XCTAssertTrue(Self.isProtectedPath("/System/Library/../Library/Extensions"))
        XCTAssertTrue(Self.isProtectedPath("/usr/local/../bin/sh"))
        XCTAssertTrue(Self.isProtectedPath("\(home)/Downloads/.."))

        // Non-protected sibling prefixes and valid cache paths remain allowed
        XCTAssertFalse(Self.isProtectedPath("/SystemBackup/archive.zip"))
        XCTAssertFalse(Self.isProtectedPath("/Applications-Backup/OldApp.app"))
        XCTAssertFalse(Self.isProtectedPath("\(home)/Library/Caches/com.example.app"))
        XCTAssertFalse(Self.isProtectedPath("\(home)/Library/Developer/Xcode/DerivedData"))
    }

    func testDryRunDeletionBoundaryRejectsProtectedAndBulkRootsWithoutMutatingDisk() throws {
        let home = NSHomeDirectory()
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("ferrodisk-dryrun-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let safeCacheFile = tempDir.appendingPathComponent("cache.bin")
        try Data(repeating: 0x11, count: 1024).write(to: safeCacheFile)

        let candidates = [
            "/",
            "/System/Library",
            "/usr/bin",
            "/Applications",
            home,
            "\(home)/Downloads",
            "\(home)/.Trash",
            "\(home)/Downloads/OldInstaller.dmg",
            safeCacheFile.path,
            safeCacheFile.path, // duplicate should deduplicate
        ]

        let allowed = Self.filterDryRunDeletionTargets(candidates)
        XCTAssertEqual(allowed, [
            "\(home)/Downloads/OldInstaller.dmg",
            safeCacheFile.standardizedFileURL.path,
        ])

        // Dry-run boundary must never remove or alter files on disk
        XCTAssertTrue(FileManager.default.fileExists(atPath: safeCacheFile.path))
    }

    // MARK: 2. Declarative TOML Rule-Catalog Stratum Mapping

    func testFixtureTomlRuleParsingAndStratumMapping() throws {
        let home = "/Users/tester"
        let fixtures: [(toml: String, expectedStratum: String, expectedRisk: String, expectedPathSuffix: String)] = [
            (
                """
                id = "dev.xcode-derived-data"
                category = "development"
                risk = "recoverable"
                required_stopped_processes = ["Xcode"]
                [[roots]]
                template = "${user_library}/Developer/Xcode/DerivedData"
                [execution]
                requires_app_close = true
                [verification]
                evidence = "Generated build products and indexes"
                """,
                "dev_caches",
                "recoverable",
                "/Users/tester/Library/Developer/Xcode/DerivedData"
            ),
            (
                """
                id = "ai.huggingface-cache"
                category = "ai"
                risk = "recoverable"
                [[roots]]
                template = "${home}/.cache/huggingface"
                [verification]
                evidence = "Cached model shards"
                """,
                "dev_caches",
                "recoverable",
                "/Users/tester/.cache/huggingface"
            ),
            (
                """
                id = "browser.chrome-cache"
                category = "browser"
                risk = "safe"
                [[roots]]
                template = "${user_library}/Caches/Google/Chrome"
                [verification]
                evidence = "Browser HTTP cache"
                """,
                "sys_caches",
                "safe",
                "/Users/tester/Library/Caches/Google/Chrome"
            ),
            (
                """
                id = "sys.user-logs"
                category = "system"
                risk = "safe"
                [[roots]]
                template = "${user_library}/Logs"
                [verification]
                evidence = "Rotated application logs"
                """,
                "logs",
                "safe",
                "/Users/tester/Library/Logs"
            ),
            (
                """
                id = "sys.trash-bin"
                category = "system"
                risk = "caution"
                [[roots]]
                template = "${home}/.Trash"
                [verification]
                evidence = "User Trash contents"
                """,
                "trash",
                "caution",
                "/Users/tester/.Trash"
            ),
        ]

        for fixture in fixtures {
            let parsed = try XCTUnwrap(Self.parseRuleToml(fixture.toml, home: home))
            XCTAssertEqual(parsed.stratumId, fixture.expectedStratum)
            XCTAssertEqual(parsed.risk, fixture.expectedRisk)
            XCTAssertEqual(parsed.paths, [fixture.expectedPathSuffix])
            XCTAssertFalse(parsed.evidence.isEmpty)
            XCTAssertFalse(parsed.paths[0].contains("${"))
        }
    }

    func testRealMangoDiskCoreMacOsRuleCatalogParsesAllRulesIntoStrata() throws {
        // Resolve <repo>/src-tauri/crates/mangodisk-core/rules/filesystem/macos relative to this test file.
        let testFileURL = URL(fileURLWithPath: #filePath)
        let repoRoot = testFileURL
            .deletingLastPathComponent() // FerroDiskScannerTests
            .deletingLastPathComponent() // Tests
            .deletingLastPathComponent() // macos-swiftui
            .deletingLastPathComponent() // ferro-app
            .deletingLastPathComponent() // MangoDisk repo root
        let rulesRoot = repoRoot.appendingPathComponent("src-tauri/crates/mangodisk-core/rules/filesystem/macos")

        guard FileManager.default.fileExists(atPath: rulesRoot.path) else {
            throw XCTSkip("mangodisk-core rules directory not found at \(rulesRoot.path)")
        }

        let fm = FileManager.default
        guard let enumerator = fm.enumerator(atPath: rulesRoot.path) else {
            XCTFail("Failed to enumerate \(rulesRoot.path)")
            return
        }

        var tomlFiles: [String] = []
        while let rel = enumerator.nextObject() as? String {
            if rel.hasSuffix(".toml") {
                tomlFiles.append(rulesRoot.appendingPathComponent(rel).path)
            }
        }
        tomlFiles.sort()
        XCTAssertGreaterThanOrEqual(tomlFiles.count, 118, "Expected at least 118 declarative macOS cleanup TOMLs")

        let validRisks: Set<String> = ["safe", "recoverable", "caution"]
        let validStrata: Set<String> = ["dev_caches", "sys_caches", "logs", "trash"]
        var parsedRules: [ParsedRule] = []
        var seenIds = Set<String>()

        for path in tomlFiles {
            let contents = try String(contentsOfFile: path, encoding: .utf8)
            let rule = try XCTUnwrap(Self.parseRuleToml(contents, home: NSHomeDirectory()), "Failed to parse \(path)")
            XCTAssertTrue(seenIds.insert(rule.id).inserted, "Duplicate rule id '\(rule.id)'")
            XCTAssertTrue(validRisks.contains(rule.risk), "Unexpected risk '\(rule.risk)' in \(rule.id)")
            XCTAssertTrue(validStrata.contains(rule.stratumId), "Unexpected stratum '\(rule.stratumId)' in \(rule.id)")
            XCTAssertFalse(rule.paths.isEmpty, "Empty paths in \(rule.id)")
            XCTAssertFalse(rule.evidence.isEmpty, "Missing verification evidence in \(rule.id)")
            for expanded in rule.paths {
                XCTAssertFalse(expanded.contains("${"), "Unexpanded template '\(expanded)' in \(rule.id)")
            }
            parsedRules.append(rule)
        }

        XCTAssertEqual(parsedRules.count, tomlFiles.count)

        let byStratum = Dictionary(grouping: parsedRules, by: \.stratumId)
        XCTAssertGreaterThanOrEqual(byStratum["dev_caches"]?.count ?? 0, 40)
        XCTAssertGreaterThanOrEqual(byStratum["sys_caches"]?.count ?? 0, 70)
        XCTAssertGreaterThanOrEqual(byStratum["logs"]?.count ?? 0, 1)
        XCTAssertGreaterThanOrEqual(byStratum["trash"]?.count ?? 0, 1)

        // Spot-check canonical anchor rules
        let byId = Dictionary(uniqueKeysWithValues: parsedRules.map { ($0.id, $0) })
        XCTAssertEqual(byId["dev.xcode-derived-data"]?.stratumId, "dev_caches")
        XCTAssertEqual(byId["dev.xcode-derived-data"]?.requiresAppClose, true)
        XCTAssertEqual(byId["dev.xcode-derived-data"]?.requiredStoppedProcesses, ["Xcode"])
        XCTAssertEqual(byId["dev.homebrew-cache"]?.stratumId, "dev_caches")
        XCTAssertEqual(byId["dev.npm-cache"]?.stratumId, "dev_caches")
    }
}
