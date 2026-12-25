<div align="center">

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/assets/icon-dark.png">
  <img src="docs/assets/icon.png" alt="Graph" width="144" height="144">
</picture>

# Graph

**The native, fast Git client for macOS.**

A dense, native Git client built for multi-lane commit graphs at 120 Hz, instant side-by-side diffs, visual three-way merges, and zero friction.

<p>
  <img src="https://img.shields.io/badge/macOS-14%2B-0B0B0C?style=flat-square&logo=apple&logoColor=white" alt="macOS 14+">
  <img src="https://img.shields.io/badge/SwiftUI%20%26%20AppKit-0B0B0C?style=flat-square&logo=swift&logoColor=F05138" alt="SwiftUI & AppKit">
  <img src="https://img.shields.io/badge/Liquid%20Glass-0B0B0C?style=flat-square&logo=apple&logoColor=A1A1AA" alt="Liquid Glass">
  <img src="https://img.shields.io/badge/120%20Hz-CoreGraphics-0B0B0C?style=flat-square" alt="120 Hz CoreGraphics">
  <img src="https://img.shields.io/badge/Git-System%20CLI-0B0B0C?style=flat-square&logo=git&logoColor=F05032" alt="System Git">
  <img src="https://img.shields.io/badge/Local%20AI-No%20cloud%20proxy-0B0B0C?style=flat-square" alt="Local AI">
  <a href="LICENSE"><img src="https://img.shields.io/badge/license-BSD--3--Clause-0B0B0C?style=flat-square" alt="BSD 3-Clause license"></a>
</p>

<p>
  <a href="https://github.com/sponsors/duongductrong"><img src="https://img.shields.io/badge/Sponsor-%E2%9D%A4-ff69b4?style=flat-square&logo=github&logoColor=white" alt="GitHub Sponsors"></a>
  <a href="https://ko-fi.com/duongductrong"><img src="https://img.shields.io/badge/Ko--fi-Donate-FF5E5B?style=flat-square&logo=ko-fi&logoColor=white" alt="Ko-fi"></a>
</p>

<img src="docs/assets/social-preview.webp" alt="Graph: the Commit Graph window over an electric cobalt Liquid Glass backdrop" width="100%">

</div>

---

## What is Graph?

Graph is a native macOS Git client designed to feel like part of macOS—never Electron, never a wrapped webview. It opens dense repositories immediately, draws multi-lane commit histories smoothly at 120 Hz, and keeps staging, diffing, merging, and rebasing right under your fingers.

Graph uses libgit2 for local HEAD, single-commit and file preview reads. It falls back to system `git` for unsupported revisions and missing objects. History walks, status, writes and network operations still use system `git`, preserving your SSH agent, signing keys, hooks and credential helpers.

## Features

| | Module | What it does |
|---|---|---|
| 🌿 | **Commit Graph** | Multi-lane colored branch history rendered in a virtualized AppKit `NSTableView` with CoreGraphics cells and O(1) row heights—staying inside an 8.3 ms frame budget at 120 Hz. |
| 📄 | **Commit previews** | Browse changed files as a list or by folder in the right or bottom panel. Click a file to preview its diff, or use the folder button to browse all files at that commit. Press Escape to return to history. |
| 📝 | **Markdown** | Preview Markdown files and commit messages with JSON syntax colours and offline Mermaid diagrams. Use a `mermaid` code fence. Invalid diagrams, diagrams over 32 KB and diagrams after the first eight in a document remain as source. |
| 🔀 | **Diff & Compare** | Side-by-Side, Blocks, and Unified diffs with word-level LCS highlights, curved connector ribbons, Tree-sitter syntax highlighting for [31 languages and formats](docs/SYNTAX_HIGHLIGHTING.md), including JSX/TSX and embedded code, visual binary diff, and A/B file history. |
| ✏️ | **Working Copy & Staging** | Stage or unstage files with checkboxes in Changes, review the staged and unstaged diffs, and stage, unstage, or discard individual hunks and lines. Amend commits in place. |
| 👤 | **Commit Identity** | Set your global name and email in Settings → Git. Override either field in Repository → Commit Identity, or click the identity beside Commit in Changes or Quick Commit. |
| 🧩 | **3-Way Merge & Rebase** | Resolve conflicts visually across Current HEAD (A), Live Result, and Incoming (B) with Base comparison, plus interactive rebase tools. |
| 🔎 | **Merge Preview & Resolution Review** | Preview committed branches before merging with Ours / Result / Theirs, Base, conflict diagnostics and a topology diagram. Review a two-parent merge's resolution patch or changes made while resolving an active merge. |
| ✨ | **Local AI Commit Agents** | Pipe staged diffs to Claude Code, Codex, Gemini CLI, OpenCode, or any custom local shell command—with quick style chips and automatic fence/ANSI cleanup. |
| ⚡ | **Quick Commit & CLI** | Summon a floating Quick Commit panel via global shortcut, menu bar companion, or the bundled `graph` CLI (`graph quick`, `graph commit`, `graph open`). Press `⇧Space` to switch between the staged and unstaged diffs of a partially staged file. |
| 🗂️ | **Worktrees & Tabs** | Create and switch native Git worktrees, drag to reorder repositories in a Liquid Glass tab strip, and jump between repos with `⇧⌘O`. |
| 🚀 | **Quick Launch & Askpass** | Auto-detects 30+ installed editors and terminals (Cursor, Zed, VS Code, Xcode, Ghostty, iTerm2…) and answers SSH/HTTPS prompts inline with bundled `graph-askpass`. |

A lightweight menu bar companion keeps Quick Commit and your active repositories one click or keystroke away. Every feature is available without a license key or account.

## Designed for the Mac

- **One continuous sheet.** SwiftUI and AppKit from macOS 14, with Liquid Glass on macOS 26 for everything that floats or acts, and transparent panes that carry the window's wallpaper-tinted surface without heavy plates.
- **Engineered down to CoreGraphics.** Commit history, changed files, and wrapped diff views use recycled AppKit cells and O(1) height calculations so trackpad scrolling stays locked at 120 Hz.
- **Colour means Git.** Lanes identify branches; green, red, blue and yellow mark additions, deletions, modifications and conflicts. Nothing else is coloured.
- **Keyboard first.** Switch panes, filter refs, step through hunks, and jump across repositories without leaving the keyboard.

See [`docs/DESIGN_SYSTEM.md`](docs/DESIGN_SYSTEM.md) and [`docs/ARCHITECTURE.md`](docs/ARCHITECTURE.md) for the full design language and architecture.

## Built for local workflows

1. **Zero sandbox, real system `git`.** Runs your installed `git` directly so SSH config, hooks, GPG/SSH signing, and credential helpers work without extra setup.
2. **Inline authentication.** The bundled `graph-askpass` helper answers SSH passphrases and HTTPS tokens natively, with SSH agent and GitHub CLI discovery built in.
3. **Foundation Git engine.** Git execution, diff parsing, word-level LCS, conflict parsing, and graph layout have zero UI imports and are unit-tested alongside 120 Hz scroll performance benchmarks.
4. **No cloud proxy for AI.** Local AI commit generation pipes staged diffs straight to CLI agents already installed on your Mac—no extra subscriptions and no middleman servers.
5. **Quiet in-app updates.** Developer ID signed and notarized DMG releases ship with automatic Sparkle updates.

## Privacy

- No account, no analytics, no telemetry.
- All Git commands, diffing, and Tree-sitter highlighting run 100% locally on your Mac.
- Remote Git operations include background fetches when enabled. Sparkle checks for app updates, and your configured AI CLI may send the staged diff to its provider when you request a commit message. See the [security policy](SECURITY.md) for details.

## Requirements

- macOS 14 Sonoma or later (Liquid Glass on macOS 26)
- System `git` (Xcode Command Line Tools or Homebrew)

Merge Preview requires Git 2.39+; resolution review requires Git 2.35+. Local inspection of partial clones requires Git 2.46+ and uses objects already available locally. See the [workflow guide and verification report](docs/GIT_VISUAL_WORKFLOWS.md) for entry points, limits and tested versions.

## Download

Download the signed and notarized DMG from the [latest release](https://github.com/duongductrong/Graph/releases/latest).

## Build from source

With Xcode 26 or later installed, run these commands from the repository root.

```sh
make build
make test
```

`make build` creates a universal Release app at `build/local/Build/Products/Release/Graph.app`. `make test` runs the Debug test suite on the current Mac. Both use ad hoc signing without an Apple developer account.

The local Release build disables the hardened runtime so it can load Sparkle without a team ID. The distribution pipeline retains the hardened runtime.

The project uses Swift Package Manager for its public dependencies. No sibling checkout or license service is required. See [CONTRIBUTING.md](CONTRIBUTING.md) for tests and contribution steps.

## Project layout

The source code follows a strict feature-first layout with a Foundation-only core:

```
Graph/
  App/            Entry point, window scenes, menu commands, menu bar companion, Sparkle updater.
  DesignSystem/   Tokens and surfaces: Palette, Typography, Metrics, Radius, Surface.
  Components/     Shared SwiftUI & AppKit views (RowControls, GlassBackgroundView, AvatarView).
  Features/       Changes, Compare, Diff, History, Merge, QuickCommit, Rebase, Repository, Settings, Sidebar, Terminal.
  Core/           Pure Foundation: Git, Diff, Merge, Graph layout, AI, Askpass, Updates.
GraphCLI/         Bundled `graph` CLI helper (`graph quick`, `graph commit`, `graph open`).
AskpassHelper/    Bundled `graph-askpass` helper for inline SSH & HTTPS prompts.
GraphTests/       Unit, workflow, and 120 Hz scroll performance tests.
www/              Marketing website (TanStack Start + Tailwind CSS).
docs/             Design system, architecture, release guide, and visual assets.
```

## Roadmap

- [x] 120 Hz virtualized Commit Graph, multi-repo Liquid Glass tabs, and Repository Switcher
- [x] Side-by-side, Blocks, and Unified diffs with Tree-sitter syntax & visual binary diff
- [x] Inline hunk & line staging, 3-way merge conflict resolver, and interactive rebase tools
- [x] Local AI commit agents, Quick Commit panel, menu bar companion, and `graph` CLI
- [x] Git worktrees, Quick Launch (30+ apps), `graph-askpass`, and Sparkle updates
- [x] Submodule management & blame annotations
- [ ] Pull request & code review drawer

## License

Graph is licensed under the [BSD 3-Clause License](LICENSE). Copyright © 2026 Trong Duong Duc. Third-party components retain their own licenses; see [THIRD_PARTY_LICENSES.md](docs/THIRD_PARTY_LICENSES.md).

## Contact

- [Open an issue](https://github.com/duongductrong/Graph/issues/new/choose) to report a bug, suggest an improvement, or ask a question.
- Read the [contributing guide](CONTRIBUTING.md) and [Code of Conduct](CODE_OF_CONDUCT.md) before opening a pull request.
- Follow the [security policy](SECURITY.md) to report a vulnerability privately.

<div align="center">
<sub>Made with care for the Mac.</sub>
</div>
