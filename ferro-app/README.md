# FerroDisk

Native macOS SwiftUI 6 + pure-Ferro MVU rewrite of MangoDisk — zero WebView, zero `Canvas`, zero `.drawingGroup()`, zero `TimelineView`, and 100% token-driven unthemed controls hydrated from `@ferro/theme@1`.

## Highlights (`ferrodisk-v0.2.0`)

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
