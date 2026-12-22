# Flintlet

A lightweight native macOS local LLM launcher powered by Ollama.

Flintlet is designed around one idea: **AI you use without feeling like you're using AI.** Instead of opening a heavy chat window and typing long prompts, Flintlet floats above your workspace, adapts to your frontmost app, helps you reference and manage local files quickly, and keeps you in control.

# Screenshot
<img width="682" height="224" alt="image" src="https://github.com/user-attachments/assets/7eb23f57-3f41-4d69-bed4-c11758c2228e" />
<img width="681" height="337" alt="image" src="https://github.com/user-attachments/assets/635762d9-b9eb-4b05-9c9e-3ace86ae885c" />
<img width="682" height="289" alt="image" src="https://github.com/user-attachments/assets/9ded8870-fc74-47da-bcca-c67a795623b9" />

> **Status:** Pre-release (`v0.2.0`). The UI is currently English-only. In **AI mode**, Flintlet only outputs suggested text and commands—it does **not** automatically execute them. In **File Operations mode**, Flintlet runs supported local file actions directly in Swift after showing a live preview (with confirmation for destructive or conflicting actions).

## Key Features (v0.2.0)

### Menu Bar Launcher, Floating `NSPanel` & Global Hotkey
- **Instant toggle from anywhere:** Runs as a lightweight menu bar accessory app (hidden from the Dock and `⌘Tab`) with a borderless, non-activating floating panel (`680 pt` wide) that preserves your frontmost app's focus and context.
- **Customizable global hotkey (no Accessibility permission):** Powered by Carbon APIs. Defaults to `⌥Space`, includes 4 presets (`⌥Space`, `⌥⌘Space`, `⌃⇧Space`, `⌃⌥Space`), and lets you record any valid shortcut (`Esc` cancels). Automatically detects conflicts, rolls back to the previous shortcut, and highlights conflicts with an orange indicator.
- **Smart window handling:** Anchors resizing to the top edge, joins all Spaces and full-screen overlays, remembers your dragged position across sessions, and offers **Reset Position** in the menu bar menu.
- **`Panel` / `Pinned` mode (`⌘⇧P`):** Auto-hides on blur in `Panel` mode, or stays open in `Pinned` mode for drag-and-drop workflows (`Esc` unpins before closing).
- **Keyboard-first & IME-safe:** Full keyboard navigation with layered `Esc` behavior (close menu → dismiss `@` suggestions → close Settings → stop streaming → unpin → hide), standard editing shortcuts (`⌘Z`/`⌘X`/`⌘C`/`⌘V`/`⌘A`), and Japanese IME composition protection.

### Path Token Editor & Fast File Input
- **Auto-resizing input with blue path tokens:** Built on `NSTextView` (`20–66 pt`). Existing file/folder paths (and target paths starting with `~/` or containing multiple `/` in File Operations mode) collapse into compact blue tokens. Hover to see the full path tooltip, double-click to expand and edit the raw path, and copy/cut transparently as raw paths.
- **3 extra ways to insert files:** Drag and drop onto the panel or input bar, pick multiple items via `NSOpenPanel` (`⌘O`), or import your current **Finder selection** (`⌘⇧F`, links directly to Automation settings if permission is denied).

### 3-Tier Hybrid `@` File & Folder Autocomplete
Type `@` (or a path starting with `/` or `~/`) to find and insert local paths quickly (up to 8 suggestions):
- **Tier 1 — In-memory index:** Scans `Desktop`, `Documents`, and `Downloads` (up to 2,000 items each, skipping hidden files, packages, `node_modules`, `.git`, `DerivedData`, `.build`, `Pods`, `.Trash`, and `__pycache__`), plus quick shortcuts (`Desktop`, `Documents`, `Downloads`, `Home (~)`, `Applications`, `/ (Root)`).
- **Tier 2 — Dynamic directory scan:** Lists folder contents as you type paths (merges `/System/Applications` and Utilities into `/Applications` views). Press `→` at the end of the input (or click `>`) to browse inside folders (excluding `.app` bundles).
- **Tier 3 — Spotlight fallback:** Runs a debounced (140 ms) async `/usr/bin/mdfind` query under your home folder (`~`) for queries of 2+ characters (up to 30 results, skipping `/Library/Caches/` and `/.Trash/`).
- **Smart matching & keyboard control:** Normalizes case, Unicode NFC, width, and Hiragana/Katakana, with **Kana-to-Romaji** matching, subsequence matching, typo tolerance (Levenshtein distance), and parent-folder matching. Navigate with `↑` / `↓`, insert with `Tab` (or `↩` after navigating), browse with `→`, and dismiss with `Esc`. Automatically quotes paths containing spaces, quotes, backslashes, or `&&`.

### File Operations Fast Path (No Ollama Required)
Toggle **File Operations** in the header to execute common file tasks locally in Swift—even if Ollama is stopped or not installed:
- **8 supported operations** (English and Japanese aliases): `copy` (`cp`, `コピー`), `move` (`mv`, `移動`), `rename` (`rn`, `リネーム`, `名前変更`), `trash` (`delete`, `del`, `remove`, `ゴミ箱`, `ごみ箱`, `削除`), `mkdir` (`new folder`, `フォルダ作成`), `open` (`開く`), `reveal` (`show`, `表示`), and `info` (`stat`, `size`, `情報`).
- **Batch (`N×M`) & `&&` chaining:** Combine multiple steps (e.g. `mkdir ~/Desktop/out/ && copy <file> to ~/Desktop/out/`). A virtual filesystem validator previews each step and checks downstream paths before anything touches disk.
- **Ambiguity & safety checks:** `move` targets a single destination folder (with a one-click **Switch to Copy** action for multiple destinations). Permanent deletion (`rm`) is blocked with **Use Trash Instead**. Name conflicts trigger automatic **Keep Both** numbering, case-only renames use a temp step safely, and extension changes display a warning.
- **Command preview & reverse-order Undo:** Displays the equivalent quoted shell command (`Copy Cmd` / `⌘⇧C`), falls back cleanly via **Ask AI**, and supports one-click reverse-order **Undo** for mutating batches (`copy`, `move`, `rename`, `trash`, `mkdir`).

### Local Clipboard Log Analyzer (`⌘⇧L`)
- Scans clipboard text locally without Accessibility permission—strips ANSI codes, trims huge logs (over 200,000 chars), and detects `Composer`, `npm / Node`, `pip / Python`, `Cargo / Rust`, `Swift / Xcode`, or generic logs.
- Immediately outputs matched error/conflict lines count, extracted version constraints, and a concrete first-check hint, then streams a 3-line local AI summary (`Error / Conflict`, `Versions`, `Check First`).

### Active App Context, Quick Actions & Streaming Inference
- **Context-aware prompts:** Updates automatically from your frontmost app via `NSWorkspace` when opening the panel or Context menu. Switch manually to `Auto`, `General (No App)`, any running app, or presets (`Terminal`, `Safari`, `VS Code`).
- **Tailored Quick Actions:** One-click prompt chips tuned for Finder, Terminal/iTerm2/Warp, Xcode/VS Code, Safari/Chrome, and General (such as `Organize by extension`, `Dry-run`, `Explain log`, `Explain compiler error`, `Summarize (3 bullets)`, and `Rewrite politely`).
- **Fast streaming & cleanup:** Streams from `http://127.0.0.1:11434/api/chat` (`keep_alive: "15m"`, `temperature: 0.1`, `120 s` timeout) with `Stop` / `Esc` cancellation, automatic outer code-fence stripping, and a one-click **Copy (`⌘⇧C`)** button. Auto-starts Ollama and retries once if unreachable mid-request.
- **`Think` toggle:** Defaults to `OFF` so lightweight models stay snappy. When enabled, reasoning stays hidden behind `Thinking…` while only the final response streams into the output card.

### Hardware-Aware Model Recommendations & In-Panel Settings (`⌘,`)
- **Hardware detection & Mac icon:** Detects Apple Silicon vs. Intel (Rosetta-safe), physical RAM, and Apple Silicon's Metal working set limit (`MTLDevice.recommendedMaxWorkingSetSize`, reserving 2.5 GB for macOS), while evaluating Intel Macs as CPU-only (capping the snappy budget at ~2.6 GB). Displays the matching SF Symbol (`MacBook`, `iMac`, `Mac mini`, `Mac Studio`, `Mac Pro`, or `Mac Desktop`) via `hw.model`, `IODeviceTree:/product`, and internal battery fallback.
- **Recommended for This Mac:** Suggests up to 3 tailored slots (`Recommended`, `Code`, and `Larger (Tight)` / `Larger (CPU)` / `Alt Large`) and syncs the default starter model automatically.
- **12 curated Quick Pull models:** Shown together in a wrapped flow layout with architecture-specific size estimates (e.g., MLX vs. Intel builds for `gemma4` / `qwen3.5`), fit badges (`Tight`, `CPU`, `Heavy`), and hover tooltips. Heavy models remain clickable if you want to try them, and any custom tag can be pulled manually.
- **Unified Settings (`Models` & `Shortcut`):** Switch active models, view sizes, pull new models with progress tracking, and delete models with a confirmation dialog—all inside the launcher panel.
- **Automatic Ollama setup & monitoring:** Auto-launches `Ollama.app` or `ollama serve` if port `11434` isn't responding. If Ollama isn't installed, installs via Homebrew (`brew install --cask ollama`) or downloads and extracts `Ollama-darwin.zip` to `/Applications` (with optional `/usr/local/bin/ollama` symlink command), then checks health every 15 seconds while ready.

### Lightweight Solid UI
- Built purely with native SwiftUI, AppKit, Combine, Carbon, Metal, and IOKit—no Electron or third-party runtimes.
- Flat, solid rounded-capsule design using native system colors, your accent color, and 1 px hairline borders with no blur or glass effects.

## Keyboard Shortcuts

| Shortcut | Action |
| --- | --- |
| `⌥Space` | Toggle Flintlet from anywhere (customizable) |
| `↩` | Send prompt / Run safe File Operation / Confirm navigated `@` item |
| `⌘↩` | Confirm & run destructive or `Keep Both` File Operation |
| `↑` / `↓` / `Tab` / `→` | Navigate `@` suggestions, insert path, or browse into folder at end |
| `⌘O` | Open file & folder picker |
| `⌘⇧F` | Import Finder selection |
| `⌘⇧L` | Analyze log from clipboard locally |
| `⌘⇧C` | Copy AI response (or shell command in File Operations mode) |
| `⌘⇧P` | Toggle `Panel` / `Pinned` mode |
| `⌘,` | Open / close Settings (`Models` / `Shortcut`) |
| `Esc` | Layered close / cancel / unpin / hide |

## Safety Design

- **AI mode is output-only:** Flintlet never runs LLM-generated commands automatically. Review and copy them before executing.
- **Guarded File Operations:** Never runs permanent deletion (`rm`), blocks writes/trash on protected system and core user folders (`/`, `/System`, `/usr`, `/bin`, `/sbin`, `/etc`, `/private/etc`, `/dev`, `/cores`, `~`, `Desktop`, `Documents`, `Downloads`, `Library`, `/Applications`, `/Users`), uses **Keep Both** instead of overwriting, requires `⌘↩` for destructive or conflict actions, previews the shell command, and supports Undo.
- **Conservative system prompt:** Context-specific instructions tell the local model to skip filler, avoid inventing unseen causes, quote paths with spaces, and never emit destructive delete commands (`rm`, `rm -rf`) unless explicitly asked.
- **100% local & permission-light:** All model traffic stays on `127.0.0.1:11434`. Global hotkey and clipboard log scanning require no Accessibility permission; Finder Automation permission is only needed when you trigger Finder import (`⌘⇧F`).

## Requirements

- macOS 14.0 (Sonoma) or later
- Apple Silicon or Intel Mac (Universal Binary)
- [Ollama](https://ollama.com/) (required for AI mode; optional for File Operations mode—Flintlet can start or install it automatically)

## Installation

1. Download `Flintlet-0.2.0.dmg` from the [Releases](https://github.com/tak-japan/Flintlet/releases) page.
2. Open the DMG and drag `Flintlet.app` into your `Applications` folder.
3. Launch Flintlet. If macOS blocks the app on first open because it is unsigned/unnotarized, allow it from **System Settings → Privacy & Security**.
4. Flintlet opens on first launch—press `⌥Space` anytime afterward to toggle it from the menu bar.
5. Follow the setup card (or open **Settings** with `⌘,`) to start/install Ollama and pull a recommended model for your Mac.

## Building from Source

```bash
git clone [https://github.com/tak-japan/Flintlet.git](https://github.com/tak-japan/Flintlet.git)
cd Flintlet
open Flintlet.xcodeproj
```

Select the `Flintlet` scheme in Xcode and build/run (deployment target: macOS 14.0+).

## Current Limitations (v0.2.0)

- Pre-release build (`v0.2.0`)—unsigned/unnotarized; expect refinements before `v1.0.0`
- English-only UI
- Single-turn prompts (no conversation history yet)
- AI mode cannot invoke File Operations or execute commands automatically (no Tool Calling yet)
- `@` directory scan skips hidden dotfiles, and Spotlight fallback searches under your home folder (`~`)
- Finder import (`⌘⇧F`) requires macOS Automation permission for Finder

## License

This project is licensed under the MIT License. See the [LICENSE](LICENSE) file for details.
