import FerroDiskAcp
import FerroDiskScanner
import Foundation
import os

// MARK: - Embedded Strictly Read-Only MCP Server (JSON-RPC 2.0 over stdio NDJSON)

private func writeJsonLine(_ object: [String: Any]) {
    guard JSONSerialization.isValidJSONObject(object),
          let data = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]) else {
        return
    }
    var line = data
    line.append(0x0A)
    FileHandle.standardOutput.write(line)
}

private func respondResult(id: Any, result: [String: Any]) {
    writeJsonLine([
        "jsonrpc": "2.0",
        "id": id,
        "result": result,
    ])
}

private func respondError(id: Any, code: Int, message: String) {
    writeJsonLine([
        "jsonrpc": "2.0",
        "id": id,
        "error": [
            "code": code,
            "message": message,
        ],
    ])
}

private func toolTextResult(jsonObject: [String: Any], isError: Bool = false) -> [String: Any] {
    let text: String
    if JSONSerialization.isValidJSONObject(jsonObject),
       let data = try? JSONSerialization.data(withJSONObject: jsonObject, options: [.sortedKeys]),
       let str = String(data: data, encoding: .utf8) {
        text = str
    } else {
        text = "{}"
    }
    return [
        "content": [
            [
                "type": "text",
                "text": text,
            ],
        ],
        "isError": isError,
    ]
}

private func expandUserPath(_ raw: String?) -> String {
    let home = NSHomeDirectory()
    guard let raw = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
        return home
    }
    if raw == "~" { return home }
    if raw.hasPrefix("~/") {
        return home + String(raw.dropFirst(1))
    }
    return URL(fileURLWithPath: raw).standardizedFileURL.path
}

private func readOnlyToolDefinitions() -> [[String: Any]] {
    let readOnlyHints: [String: Any] = [
        "readOnlyHint": true,
        "destructiveHint": false,
        "idempotentHint": true,
        "openWorldHint": false,
    ]
    return [
        [
            "name": "ferro_get_dossier",
            "description": "Read-only summary of root volume space, top home directories, learned machine memory, and quick well-known developer footprint totals.",
            "inputSchema": [
                "type": "object",
                "properties": [String: Any](),
                "additionalProperties": false,
            ],
            "annotations": readOnlyHints,
        ],
        [
            "name": "ferro_drill_directory",
            "description": "Read-only fast Darwin bulk analysis of a directory returning largest child entries and totals.",
            "inputSchema": [
                "type": "object",
                "properties": [
                    "path": [
                        "type": "string",
                        "description": "Directory path to inspect (defaults to home directory).",
                    ],
                    "max_entries": [
                        "type": "integer",
                        "description": "Maximum child entries to return (1-100, default 25).",
                    ],
                ],
                "additionalProperties": false,
            ],
            "annotations": readOnlyHints,
        ],
        [
            "name": "ferro_scan_dev_footprints",
            "description": "Read-only audit of Git worktrees (safety-classified), rebuildable build outputs, containers/VMs, ML model weights, and Xcode caches.",
            "inputSchema": [
                "type": "object",
                "properties": [
                    "extra_roots": [
                        "type": "array",
                        "items": ["type": "string"],
                        "description": "Optional additional developer root directories to scan.",
                    ],
                    "min_mb": [
                        "type": "integer",
                        "description": "Minimum finding size in decimal MB (default 50).",
                    ],
                    "max_seconds": [
                        "type": "number",
                        "description": "Optional soft scan deadline in seconds (default 12.0).",
                    ],
                ],
                "additionalProperties": false,
            ],
            "annotations": readOnlyHints,
        ],
        [
            "name": "ferro_search_large_files",
            "description": "Read-only search for the largest files under a directory using Darwin bulk scanning.",
            "inputSchema": [
                "type": "object",
                "properties": [
                    "path": [
                        "type": "string",
                        "description": "Root directory to search (defaults to home directory).",
                    ],
                    "min_mb": [
                        "type": "integer",
                        "description": "Minimum file size in decimal MB (default 100).",
                    ],
                    "limit": [
                        "type": "integer",
                        "description": "Maximum files to return (1-100, default 25).",
                    ],
                ],
                "additionalProperties": false,
            ],
            "annotations": readOnlyHints,
        ],
        [
            "name": "ferro_check_apfs_snapshots",
            "description": "Read-only inspection of local APFS Time Machine snapshots on the root volume.",
            "inputSchema": [
                "type": "object",
                "properties": [String: Any](),
                "additionalProperties": false,
            ],
            "annotations": readOnlyHints,
        ],
    ]
}

private func runReadOnlyCommand(executable: String, args: [String], timeoutSeconds: Double = 5.0) -> (exitCode: Int32, stdout: String) {
    let proc = Process()
    let outPipe = Pipe()
    proc.executableURL = URL(fileURLWithPath: executable)
    proc.arguments = args
    proc.standardOutput = outPipe
    proc.standardError = FileHandle.nullDevice
    do {
        try proc.run()
    } catch {
        return (-1, "")
    }
    let dataBox = OSAllocatedUnfairLock<Data>(initialState: Data())
    let readGroup = DispatchGroup()
    readGroup.enter()
    let handle = outPipe.fileHandleForReading
    DispatchQueue.global(qos: .utility).async {
        let captured = handle.readDataToEndOfFile()
        dataBox.withLock { $0 = captured }
        readGroup.leave()
    }
    let sem = DispatchSemaphore(value: 0)
    proc.terminationHandler = { _ in sem.signal() }
    if sem.wait(timeout: .now() + timeoutSeconds) == .timedOut {
        proc.terminate()
        usleep(50_000)
        if proc.isRunning { kill(proc.processIdentifier, SIGKILL) }
        return (-1, "")
    }
    _ = readGroup.wait(timeout: .now() + 0.5)
    let text = dataBox.withLock { String(data: $0, encoding: .utf8) ?? "" }
    return (proc.terminationStatus, text)
}

private struct McpToolArgs: Sendable {
    let path: String?
    let maxEntries: Int
    let extraRoots: [String]
    let minMB: Int
    let maxSeconds: Double
    let limit: Int

    init(from dict: [String: Any]) {
        self.path = dict["path"] as? String
        self.maxEntries = max(1, min(100, (dict["max_entries"] as? NSNumber)?.intValue ?? 25))
        self.extraRoots = (dict["extra_roots"] as? [String]) ?? []
        self.minMB = max(0, (dict["min_mb"] as? NSNumber)?.intValue ?? 50)
        self.maxSeconds = max(1.0, min(60.0, (dict["max_seconds"] as? NSNumber)?.doubleValue ?? 12.0))
        self.limit = max(1, min(100, (dict["limit"] as? NSNumber)?.intValue ?? 25))
    }
}

private func handleToolCall(name: String, args: McpToolArgs) async -> [String: Any] {
    switch name {
    case "ferro_get_dossier":
        let vol = VolumeSpaceReader.read(atPath: "/", fallbackName: "Macintosh HD")
        let home = NSHomeDirectory()
        let homeNames = ((try? FileManager.default.contentsOfDirectory(atPath: home)) ?? [])
            .filter { !$0.hasPrefix(".") }
            .sorted()
            .prefix(24)
        let memoryStore = MachineMemoryStore()
        _ = await memoryStore.load()
        let memorySummary = await memoryStore.renderDossierSummary()
        let memorySnap = await memoryStore.snapshot()
        let payload: [String: Any] = [
            "read_only": true,
            "volume": [
                "name": vol?.name ?? "Macintosh HD",
                "total_bytes": vol?.totalBytes ?? 0,
                "free_bytes": vol?.availableBytes ?? 0,
                "used_bytes": vol?.usedBytes ?? 0,
                "free_label": MangoByteFormat.format(vol?.availableBytes ?? 0),
                "used_label": MangoByteFormat.format(vol?.usedBytes ?? 0),
            ],
            "home_path": home,
            "home_directories": Array(homeNames),
            "machine_memory": [
                "observed_scan_count": memorySnap.observedScanCount,
                "discovered_dev_roots_count": memorySnap.discoveredDevRoots.count,
                "preferences_count": memorySnap.preferences.count,
                "learned_rules_count": memorySnap.learnedRules.count,
                "summary": memorySummary,
            ],
        ]
        return toolTextResult(jsonObject: payload)

    case "ferro_drill_directory":
        let path = expandUserPath(args.path)
        let maxEntries = args.maxEntries
        let result = DarwinBulkScanner.analyzeDirectory(
            atPath: path,
            isCancelled: { false }
        )
        let children: [[String: Any]] = result.children
            .sorted { $0.bytes > $1.bytes }
            .prefix(maxEntries)
            .map { child in
                [
                    "name": child.name,
                    "path": child.path,
                    "bytes": child.bytes,
                    "size_label": MangoByteFormat.format(child.bytes),
                    "file_count": child.fileCount,
                    "dir_count": child.dirCount,
                    "is_directory": child.isDirectory,
                ]
            }
        let payload: [String: Any] = [
            "read_only": true,
            "root_path": result.rootPath,
            "total_bytes": result.totals.bytes,
            "total_label": MangoByteFormat.format(result.totals.bytes),
            "file_count": result.totals.fileCount,
            "dir_count": result.totals.dirCount,
            "skipped_count": result.totals.skippedCount,
            "children": children,
        ]
        return toolTextResult(jsonObject: payload)

    case "ferro_scan_dev_footprints":
        let extraRoots = args.extraRoots
        let minMB = args.minMB
        let maxSeconds = args.maxSeconds
        let options = DevFootprintScanOptions(
            homeDirectory: NSHomeDirectory(),
            extraRoots: extraRoots,
            minBytes: Int64(minMB) * 1_000_000,
            maxDepth: 5,
            gitTimeoutSeconds: 2.0,
            includeWellKnownLocations: extraRoots.isEmpty,
            maxScanSeconds: maxSeconds
        )
        let report = DevFootprintDetective.scan(options: options)
        let items: [[String: Any]] = report.findings.prefix(40).map { f in
            [
                "label": f.label,
                "path": f.path,
                "category": f.category.rawValue,
                "safety": f.safety.rawValue,
                "risk_label": f.safety.riskLabel,
                "can_propose_cleanup": f.canProposeCleanup,
                "allocated_bytes": f.allocatedBytes,
                "size_label": MangoByteFormat.format(f.allocatedBytes),
                "stale_days": f.staleDays,
                "impact_score": f.impactScore,
                "reason": f.reason,
                "rebuild_hint": f.rebuildHint,
            ]
        }
        let payload: [String: Any] = [
            "read_only": true,
            "duration_ms": report.durationMs,
            "total_findings": report.findings.count,
            "reclaimable_count": report.reclaimableCount,
            "protected_count": report.protectedCount,
            "reclaimable_bytes": report.reclaimableBytes,
            "reclaimable_label": MangoByteFormat.format(report.reclaimableBytes),
            "findings": items,
        ]
        return toolTextResult(jsonObject: payload)

    case "ferro_search_large_files":
        let path = expandUserPath(args.path)
        let minMB = max(1, args.minMB)
        let limit = args.limit
        let result = DarwinBulkScanner.scanLargeFiles(
            rootPath: path,
            minimumBytes: MangoByteFormat.decimalMegabytes(minMB),
            includeHidden: true,
            maxReturnedItems: limit,
            isCancelled: { false },
            onProgress: nil
        )
        let items: [[String: Any]] = result.items.prefix(limit).map { file in
            [
                "name": file.name,
                "path": file.path,
                "bytes": file.bytes,
                "size_label": MangoByteFormat.format(file.bytes),
                "modified_iso": ISO8601DateFormatter().string(from: file.modifiedAt),
            ]
        }
        let payload: [String: Any] = [
            "read_only": true,
            "root_path": path,
            "min_mb": minMB,
            "total_matching_count": result.totalMatchingCount,
            "total_matching_bytes": result.totalMatchingBytes,
            "files_checked": result.filesChecked,
            "items": items,
        ]
        return toolTextResult(jsonObject: payload)

    case "ferro_check_apfs_snapshots":
        let cmd = runReadOnlyCommand(executable: "/usr/bin/tmutil", args: ["listlocalsnapshots", "/"], timeoutSeconds: 5.0)
        let snapshots = cmd.stdout
            .split(separator: "\n", omittingEmptySubsequences: true)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { $0.contains("com.apple.TimeMachine.") || $0.hasPrefix("20") }
        let payload: [String: Any] = [
            "read_only": true,
            "exit_code": cmd.exitCode,
            "snapshot_count": snapshots.count,
            "snapshots": snapshots,
        ]
        return toolTextResult(jsonObject: payload)

    default:
        return toolTextResult(jsonObject: ["error": "Unknown read-only tool: \(name)"], isError: true)
    }
}

@main
struct FerroDiskMcpMain {
    static func main() async {
        while let line = readLine(strippingNewline: true) {
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty,
                  let data = trimmed.data(using: .utf8),
                  let message = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let method = message["method"] as? String else {
                continue
            }

            let rpcId = message["id"]
            switch method {
            case "initialize":
                guard let rpcId else { continue }
                respondResult(id: rpcId, result: [
                    "protocolVersion": "2024-11-05",
                    "capabilities": [
                        "tools": ["listChanged": false],
                    ],
                    "serverInfo": [
                        "name": "ferrodisk-mcp",
                        "version": "0.3.0",
                    ],
                ])

            case "notifications/initialized", "notifications/cancelled":
                continue

            case "ping":
                guard let rpcId else { continue }
                respondResult(id: rpcId, result: [:])

            case "tools/list":
                guard let rpcId else { continue }
                respondResult(id: rpcId, result: [
                    "tools": readOnlyToolDefinitions(),
                ])

            case "tools/call":
                guard let rpcId else { continue }
                let params = (message["params"] as? [String: Any]) ?? [:]
                guard let toolName = params["name"] as? String, !toolName.isEmpty else {
                    respondError(id: rpcId, code: -32602, message: "Missing tool name")
                    continue
                }
                let args = McpToolArgs(from: (params["arguments"] as? [String: Any]) ?? [:])
                let toolResult = await handleToolCall(name: toolName, args: args)
                respondResult(id: rpcId, result: toolResult)

            default:
                if let rpcId {
                    respondError(id: rpcId, code: -32601, message: "Method not found: \(method)")
                }
            }
        }
    }
}
