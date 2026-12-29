# FerroDisk

Native macOS SwiftUI 6 + pure-Ferro MVU rewrite of MangoDisk — zero WebView, zero `Canvas`, zero `.drawingGroup()`, zero `TimelineView`, and 100% token-driven unthemed controls hydrated from `@ferro/theme@1`.

## Highlights (`ferrodisk-v0.3.0`)

- **FERRO AI Disk & System Detective (`DevFootprintDetective` + `FerroSystemDossier`):**
  - 3-stage progressive streaming audit using Darwin `getattrlistbulk` (`ATTR_FILE_ALLOCSIZE`) across 6 concurrent workers: well-known Containers/VMs/ML/Xcode (`Docker`, `OrbStack`, `Colima`, `UTM`, `Ollama`, `Hugging Face`, `LM Studio`, `DerivedData`, `CoreSimulator`, `DeviceSupport`, `Archives`) appear in **~1 second**, followed by rebuildable project build artifacts (`target/`, `.build/`, `node_modules/`, `.next/`, `dist/`, `.venv/`, `.gradle/`, `Pods/`) and read-only safety-classified Git worktrees (`--no-optional-locks status --porcelain=v1 -b` + `for-each-ref --contains=HEAD`).
  - Strictly protects dirty, unmerged, and primary-branch Git worktrees plus tracked source code.
  - Omniscient cross-tab `FerroSystemDossier` injects live telemetry, strata, sunburst, large files, duplicates, apps, startup, health, APFS snapshots, unaccounted disk gap (`usedBytes - knownCachesBytes`), dev footprints, and learned memory context into Detective prompts.
  - Three bespoke Nano Banana forged-titanium icons bundled in `Sources/FerroDisk/Resources/`: `ferro-detective-256.png`, `ferro-memory-256.png`, and `ferro-mcp-256.png`.

- **Self-Learning On-Device `MachineMemoryStore` + `Settings → Memory`:**
  - Atomically persists 90-day folder growth observations (capped at 1,200 samples with 5-minute same-path dedup), discovered dev roots, `.keep` / `.preferClean` user decision preferences, and graduated declarative TOML rules (`~/.config/ferrodisk/learned-rules.toml` after 2+ non-protected approvals).
  - Suppresses `.keep` paths from AI proposals and exposes a 6-tab Settings sheet (`General`, `Scanning`, `Safety`, `Memory`, `Appearance`, `About`) with per-row delete and `Reset Learned Profile`.

- **Embedded Read-Only `ferrodisk-mcp` Local Tool Server:**
  - Bundled standalone Swift executable (`Contents/Resources/ferrodisk-mcp`, `1.6 MB`) speaking MCP JSON-RPC 2.0 (`2024-11-05`) over stdio NDJSON with **5 strictly read-only tools** (`ferro_get_dossier`, `ferro_drill_directory`, `ferro_scan_dev_footprints`, `ferro_search_large_files`, `ferro_check_apfs_snapshots`), auto-attached to `StdioAcpSession.mcpServers`.

- **Native Swift ACP & Streaming AI Studio (`FerroDiskAcp`):**
  - Full JSON-RPC 2.0 ACP over stdio (`StdioAcpSession`: `initialize`, `session/new` with `mcpServers`, `session/prompt`, `session/update`, `session/request_permission` with 120 s timeout auto-decline, `session/cancel`, process-group reaping).
  - Real-time NDJSON streaming for **`claude`** (`stream-json` + multi-turn `--resume`), **`codex`** (`exec --json`), and **`ollama`** (`/api/chat` streaming), plus concurrent provider probing and an offline `Local Telemetry` fallback.
  - Collapsible **Reasoning** disclosure, live **Tool Call** status rows, **Execution Plan** strip, interactive **Permission** cards, and **`SafetyGuard`-verified Cleanup Proposals** (`Read-only` auto-declines mutations; `Propose` requires explicit click for `Approve & Trash` or `Preview Cleanup` in Dry-Run mode).

- **Ultra-light runtime:** **`0.0%` CPU / `38 MB` footprint** at idle (`6` threads, `0.0` power); **`0.74%` avg CPU / `55 MB` footprint** while streaming live kernel + `libproc` process telemetry across 2,300+ PIDs. Pure-Ferro core (`ferro-mangodisk-core`) runs at **`83 KB` binary / `0.0%` CPU / `1.89 MB` RSS**.
- **Work-stealing Darwin `getattrlistbulk` scanners:**
  - `File Radar` (`scanLargeFiles`): **`197.6k files/s`** (`6.86 s` on 1.36M files, `0.10 ms` cancel).
  - `Disk Sunburst` (`analyzeDirectoryStreaming`): **`167.4k files/s`** (`12.58 s` on 2.11M files, `0.40 ms` cancel) with pure vector `SunburstWedgeShape` wedges.
  - `App Vault`: **`49.3 ms` first full tile**, **`1.73 s` total** across 45 installed apps (`ATTR_FILE_ALLOCSIZE` sparse-safe sizing + 96×96 Retina `IconCache`).
  - `Duplicates`: two-phase zero-alloc POSIX `pread` SHA-256 hashing (`~/Downloads` `11.55 GB` / `808` clusters in **`0.83 s` warm** at `14.2 GB/s`).
- **Safety & parity:** `SafetyGuard` protected-prefix & symlink-resolution enforcement (`/System`, `/var/db`, `/private/var/db`, `/var/vm`), `FileManager.trashItem` safe deletion with confirmation, **Dry-Run Only** receipt logging to `history.json` with ISO-8601 ledger export, and live `mangodisk-core` declarative TOML cleanup rule catalog loader (**118/118 macOS rules**).
- **Zero-sidebar 4-pillar shell & 6 live themes:** `Storage` (`Deep Cleanup`, `Disk Sunburst`), `Files` (`Large Files`, `Duplicates`), `System` (`Processes`, `Apps`, `Startup`, `Health`), `Activity`, `AI Core`, and 5-tab `Settings` — hot-swapping across **Ferro Dark**, **Ferro Light**, **Obsidian**, **Helms**, **Paper**, and **High Contrast (AAA)**. Every dropdown uses custom theme-stylized `.popover` `ThemedMenuPicker` (zero native macOS `Picker`/`Menu`/`Toggle`/`NSMenu`).

See [OPTIMIZATION_LEDGER.md](./OPTIMIZATION_LEDGER.md) for the complete Baseline → Cycle 12 benchmark ledger.

## Build & Test

### 1. Pure-Ferro MVU Core (`ferro-mangodisk-core`)

Copy `plugger.lock.example` to `plugger.lock` (pointing `<FERRO_UI_ROOT>` at your local `Helms-AI/ferro-ui` checkout), then compile:

```sh
ferro build --plugger plugger.lock --target macos-arm64 src/main.ferro -o .build/ferro-mangodisk-core
```

### 2. Native macOS SwiftUI App & Scanner Tests

```sh
cd macos-swiftui
swift test
swift build -c release
```

Run directly with the compiled Ferro core:

```sh
FERRO_CORE_BIN=../.build/ferro-mangodisk-core .build/release/FerroDisk
```

Or launch the standalone `FerroDisk.app` release bundle (which embeds `ferro-mangodisk-core`, fonts, and icon inside `Contents/Resources/`).
