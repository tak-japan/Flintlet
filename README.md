# Flintlet

A lightweight native macOS local LLM launcher powered by Ollama.

Flintlet is designed around one idea: **AI you use without feeling like you're using AI.** Instead of opening a heavy chat window and typing long prompts, Flintlet stays light, adapts to your frontmost app, helps you reference local files quickly, and keeps you in control.

# Screenshot
<img width="682" height="224" alt="image" src="https://github.com/user-attachments/assets/7eb23f57-3f41-4d69-bed4-c11758c2228e" />
<img width="681" height="337" alt="image" src="https://github.com/user-attachments/assets/635762d9-b9eb-4b05-9c9e-3ace86ae885c" />
<img width="682" height="289" alt="image" src="https://github.com/user-attachments/assets/9ded8870-fc74-47da-bcca-c67a795623b9" />

> **Status:** Early prototype (`v0.1.0`). The UI is currently English-only, and Flintlet only outputs suggested commands—it does **not** automatically execute them.

## Key Features (v0.1.0)

### Active App Context & Quick Actions
- **Automatic context tracking:** Follows your frontmost app via `NSWorkspace` and passes the active app name and bundle ID to the local model.
- **Manual pinning:** Switch back to `Auto`, pin any running app or preset (`Finder`, `Terminal`, `Google Chrome`, `Safari`, `Xcode`, `VS Code`), or pick `General (No App)`.
- **App-specific Quick Actions:** One-click prompt chips tailored to the target app (Terminal/iTerm2/Warp, Finder, Xcode/VS Code, Safari/Chrome, or General), plus common phrases like `summarize concisely`, `explain the error`, `create a shell script`, and `dry-run before executing`.

### 3-Tier Hybrid `@` File & Folder Autocomplete
Type `@` (or paste/type a path starting with `~/` or containing multiple `/`) to pick local files and folders fast:
- **Tier 1 — In-memory index:** Instant matches from `Desktop`, `Downloads`, `Documents`, `/Applications`, your home directory, and common root shortcuts.
- **Tier 2 — Dynamic directory scan:** Lists folder contents as you type paths (shows dotfiles when the filter starts with `.`). Click `>` next to a folder to browse inside (excluding `.app` bundles).
- **Tier 3 — Spotlight fallback:** Runs a debounced asynchronous `/usr/bin/mdfind` search when local strong matches are under 8, filtering out noisy system and build paths (such as `/System`, most of `~/Library` except iCloud Drive, `.git`, `node_modules`, and `.app` internals).
- **Smart matching:** Normalizes width, case, and Hiragana/Katakana, supports **Kana-to-Romaji** matching (with common spelling variants), subsequence matching, and typo tolerance (edit distance) for ASCII queries of 4+ characters.
- **Safe insertion:** Automatically wraps paths containing spaces in double quotes when inserted.

### Fast Streaming Inference & `Think` Fallback
- Streams responses directly from `http://127.0.0.1:11434/api/chat` with a `Stop` button for cancellation.
- **`Think` toggle** defaults to `OFF` so lightweight models stay snappy. When enabled, thinking tokens stay in the status line while only the final response streams into the output pane.
- Automatically retries without the `think` flag if a selected model returns HTTP `400` rejecting it.

### Automatic Ollama Setup, Monitoring & Model Management
- **Auto-start:** Automatically launches `Ollama.app` (in the background, hidden) or runs `ollama serve` via CLI if port `11434` isn't responding.
- **In-app 2-step onboarding:** Guides you through installing Ollama (runs the official installer after your approval, with log output, cancellation, optional `/usr/local/bin/ollama` symlink prompt, and a manual download link) and pulling a model.
- **Recommended models & custom tags:** Pull `qwen3.5:2b`, `qwen3.5:4b` (downloads `2b` first if both are selected), or any custom Ollama tag with layer info, short digest, byte count, smoothed speed, and stall detection.
- **Health monitoring & recovery:** Checks Ollama every 2.5 seconds and detects app termination. Auto-recovers if restarted externally, offers **Restart & Resume** for interrupted downloads, and provides a one-click restart/retry flow if `~/.ollama` goes missing.
- **Model Manager (`Manage`):** View installed models with sizes and total disk usage, switch the active model, add new ones, or remove models with inline confirmation.

### Lightweight Solid UI
- Built purely with native SwiftUI, AppKit, and Combine—no Electron, no heavy third-party runtimes.
- Flat, solid design using native system colors and 1 px borders with no blur or glass effects (~3 MB Universal app).

## Safety Design

- **Output-only in v0.1.0:** Flintlet never runs generated shell commands automatically. Review and copy commands manually before executing them.
- **Conservative system prompt:** Instructs the model not to emit destructive commands unless explicitly asked, to keep file paths and actions exact (`move` → `mv`, `copy` → `cp`), and to quote paths containing spaces for terminal commands.
- **100% local:** All prompts and model requests stay on `127.0.0.1:11434` via Ollama.

## Requirements

- macOS 14.0 (Sonoma) or later
- Apple Silicon or Intel Mac (Universal Binary)
- [Ollama](https://ollama.com/) (Flintlet can start it automatically or guide you through setup)

## Installation

1. Download `Flintlet-0.1.0.dmg` from the [Releases](https://github.com/tak-japan/Flintlet/releases) page.
2. Open the DMG and drag `Flintlet.app` into your `Applications` folder.
3. Launch Flintlet. If macOS blocks the app on first open because it is unsigned/unnotarized, allow it from **System Settings → Privacy & Security**.
4. Follow the in-app setup card to start/install Ollama and download a model (`qwen3.5:2b` or `qwen3.5:4b` recommended).

## Building from Source

```bash
git clone [https://github.com/tak-japan/Flintlet.git](https://github.com/tak-japan/Flintlet.git)
cd Flintlet
open Flintlet.xcodeproj
```

Select the `Flintlet` scheme in Xcode and build/run (deployment target: macOS 14.0+).

## Current Limitations (v0.1.0)

- English-only UI
- Single-turn prompts (no conversation history yet)
- Standard window (`NSPanel` + global hotkey coming in `v0.2.0`)
- Mouse/click selection for `@` suggestions (full keyboard navigation coming in `v0.2.0`)
- No automatic command execution or Tool Calling yet (planned for `v0.5.0` with preview & confirmation)

## License

This project is licensed under the MIT License. See the [LICENSE](LICENSE) file for details.
