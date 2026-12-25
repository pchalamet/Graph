# Changelog

All notable changes to Graph are documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/).

## [1.4.0] - 2026-12-22

### New

- **Merge Preview:** Inspect committed branches before merging with a three-pane Ours / Merge Result / Theirs view, optional Base comparison, conflict diagnostics, and an interactive topology diagram — right from the Sidebar, History, or Repository menu.
- **Review Merge Resolution:** Inspect how any two-parent merge commit was resolved compared with a fresh Git remerge, with file and hunk navigation, dual old/new line numbers, Raw Output toggle, and lossless patch export.
- **Changes Made While Resolving:** Compare your active merge worktree against Git's `AUTO_MERGE` snapshot directly from the Conflicts view to review every manual edit before committing.

### Improved

- Apply Graph's Tree-sitter syntax theme across Merge Preview, Review Merge Resolution, and the 3-way Conflict Resolver, with background highlighting and cached CoreText layouts that stay inside 120 Hz frame budgets.
- Make the 3-way Conflict Resolver responsive across window widths with adaptive top, header, hunk, and bottom bars plus a collapsible Conflicted Files sidebar.
- Allow Merge Preview and Review Merge Resolution sheets to resize smoothly with resizable file sidebars, word-boundary wrapping, inset macOS sidebar selection, and styled column headers.

### Fixed

- Prevent the Conflict Resolver bottom action bar from overflowing or clipping the right-hand pane and action buttons in narrower windows.
- Separate unified patch markers (`+` / `−`) and old/new line numbers cleanly so diff prefixes never collide with conflict markers or indented code.

## [1.3.0] - 2026-12-16

### New

- Read colour-coded diffs for 31 languages and formats, including Go, Rust, C/C++, C#, Java, Kotlin, Dart, Ruby, PHP, shell scripts, SQL and common configuration files.
- See syntax colours inside HTML scripts and styles, Markdown code fences, Make recipes and Dockerfile shell commands.

### Improved

- Use a shared light and dark code palette with clearer colours for parameters, builtins, escapes, headings and links.
- Recognise extensionless scripts and familiar filenames such as Dockerfile, Makefile, CMakeLists.txt and Gemfile.

### Fixed

- Highlight JSX and TSX tags, attributes and parameters correctly.
- Keep syntax colours aligned after tabs and emoji, and detect the language of each side independently when comparing files with different extensions.
- Keep neighbouring lines highlighted when a generated or minified line is too long to colour.

## [1.2.2] - 2026-12-16

### Features
- Protect pinned tabs from close shortcuts and bulk close actions (ade189b)

## [1.2.1] - 2026-12-16

### Features
- Add preview limits with show all toggles in sidebar (625f6d3)
- Show available app update in sidebar (09707b9)

## [1.2.0] - 2026-12-16

### Features
- Switch staged and unstaged diffs in Quick Commit (704979f)
- Add branch badge context menus in history (4378e75)
- Add commit identity settings (0b14d00)

### Bug Fixes
- Harden process cancellation, askpass IPC, avatar privacy, and CLI resolution (#4) (b8d9e01)

## [1.1.0] - 2026-12-15

### Features
- Added staging checkboxes to Changes (#12) (fe1a664)

## [1.0.1] - 2026-12-14

### Features
- Add documentation section to the website (7e8d3cd)
- Redesign website with single-column layout and brand morph (e5115bd)

### Bug Fixes
- Keep stash file list visible beside the diff (26a82a1)

### Chore
- docs: add community templates and security policy (#11) (e8848f7)
- test: measure stash diff against the detail column (c1e3c43)
- test: validate appcast with release download and feed URLs (25d3f91)
- perf: Scale refs, history and worktree checks for large repos (c06a15b)

### Other Changes
- Update website release downloads (c6cf9ec)

## [1.0.0] - 2026-12-12

### New

- Work in one window with repository tabs that remember their own selections, filters and scroll positions, and reopen closed tabs with ⇧⌘T.
- Browse history in a commit graph with lane layout, ref badges and an inspector that can expand inline beneath a commit.
- Read diffs side by side, in blocks or unified, with syntax highlighting for Swift, Python, TypeScript and JavaScript.
- Compare images, SVGs and other binary files visually with 2-Up, swipe, onion skin and pixel-difference modes.
- Stage, unstage or discard individual lines and hunks, and discard or delete unstaged files straight from the change list.
- Draft commit messages with a local AI command, or commit and push from a floating Quick Commit panel, menu bar companion, global shortcut or bundled `graph` command.
- Resolve three-way merge conflicts with per-side banners and inline or bulk resolve actions.
- Compare any two commits, run an interactive rebase with pick, reword, squash, fixup and drop, and stash with message, staged-only or selected-file scopes.
- Recover work from the reflog, undo resets, rebases, branch deletions and stash drops, and follow blame annotations back to earlier commits.
- Search the full history by message, author, date, path or code change, with filter chips and quick or pickaxe modes.
- Manage remotes, submodules and worktrees from the sidebar, and sign in with SSH keys, credential helpers or HTTPS tokens, which stay with git's credential helpers.
- Scroll and select smoothly in very large repositories, with background fetches keeping ahead and behind counts current.
