# Git visual workflows · M1

Implemented on `codex/git-visual-workflows`, from baseline `d17ceb33d606`. Verification date: 2026-12-19.

This milestone adds Merge Preview, Review Merge Resolution and Changes Made While Resolving. The [original audit](GIT_COMMAND_AUDIT.md) also proposes range-diff, bisect and later workflow packets; those remain roadmap items.

## Preview a merge

Right-click a local or remote branch in History or Sidebar → **Preview Merge into Current…**. The Repository menu also has **Preview Merge…** with an editable incoming revision.

The sheet reads committed tips and shows topology, changed files, conflict diagnostics, Ours / Merge Result / Theirs, and optional Base comparison. A dirty checkout can be inspected; Merge requires a clean current branch. Binary, oversized, non-UTF-8, directory and gitlink entries show metadata; supported assets can be opened in the existing full Diff window.

![Merge Preview](assets/git-visual-workflows/merge-preview.png)

Refresh after changing inputs or repository state. Merge coordinates pending staging, recomputes the preview and validates the source, target, branch and configuration before calling normal Git merge. Git hooks still run. A real conflict closes Preview and opens the existing resolver. Preview itself does not stage or resolve files and may create unreachable Git objects.

## Review a recorded merge

Right-click a two-parent merge commit → **Review Merge Resolution…**. The same action is available in the right inspector and the inline inspector's merge icon.

Git remerges the parents using its current machinery and compares that result with the recorded merge commit. The viewer retains remerge metadata and file/hunk navigation. A clean automatic merge may correctly have **No Resolution Changes**, even if its first-parent diff is large. This is not a historical recording of the user's editing session. See [Git's remerge-diff documentation](https://git-scm.com/docs/git-show).

![Review Merge Resolution](assets/git-visual-workflows/merge-resolution-review.png)

Raw Output is always available. Unknown metadata, quoted paths, invalid UTF-8 or incomplete hunks fall back to the complete original patch. **Save Original Output…** preserves its bytes; the rendered view may shorten very long lines or stop after 20,000 rows with an explicit notice.

## Review an active resolution

In Conflicts, choose **Changes Made While Resolving…**. It compares the current worktree's `AUTO_MERGE` snapshot with its working files. Refresh includes new saved edits. Continue/commit/abort can remove the source, in which case review reports that it expired. This follows [Git's AUTO_MERGE semantics](https://git-scm.com/docs/git-diff).

![Changes Made While Resolving](assets/git-visual-workflows/auto-merge-review.png)

## Compatibility and limits

| Area | Behavior |
|---|---|
| Structured Merge Preview | Git 2.39+ and a successful executable-specific capability probe |
| Remerge review | Git 2.35+, exactly two parents |
| Partial clones | Git 2.46+; missing objects fail locally, without implicit fetch |
| Runtime verified here | `/usr/bin/git`, 2.54.0 (Apple Git-157); Xcode 27.2 (27B52), macOS 27.2.1 arm64; Debug build |
| Other Git versions / macOS 14 | Version/parser gates exist; no runtime compatibility claim from this machine |
| Merge strategies | Default ort and supported fast-forward modes; custom configured strategies/options require the existing Merge action |
| Preview scope | Current branch only; committed snapshots; resolution happens after the real merge |
| Large text display | Over 5,000 lines: numbered snapshots without alignment; at most 20,000 displayed rows and 4,096 characters per displayed line |
| Raw process budget | 32 MiB per output stream by default; overflow invalidates the result |
| Attributes fingerprint | At most 512 attributes files, 1 MiB per file; rechecked before Apply |

## Verification

The XCTest fixtures cover exit-status/byte preservation, cancellation, timeout, overflow, malformed NUL records, SHA-1/SHA-256, newline/raw-byte paths, clean/conflicted merges, FF/no-FF/FF-only, multiple merge bases, rename/delete, rename/rename, file/directory, symlink, executable mode, binary and gitlink inspection. Apply tests cover hooks, stale refs/configuration, local edits, double-submit and the originating repository store. Review tests compare against real Git output, distinguish clean automatic merges from resolution edits, reject root/octopus commits, and isolate linked-worktree AUTO_MERGE state.

Native smoke used the disposable **Preview Lab** repository. Verified Sidebar entry, three-column loading, wrapping, context-menu review, native/raw output, Preview → Merge → Conflicts, resolve/stage through the existing resolver, AUTO_MERGE review, and abort. The fixture returned to its original HEAD with a clean status. Images above are actual app captures at 2360 × 1440.

Opt-in measurements on this machine, with a synthetic fixture:

| Probe | Observed result |
|---|---|
| 1,000 changed files, four preview runs | 856 / 618 / 553 / 502 ms |
| 20,000 rows × 3 columns, no wrap, 180 scroll frames | 126 live recycled cells; p50 3.18 ms, p95 3.72 ms, max 5.19 ms |

These are local test-window measurements, not production monorepo or frame-rate guarantees. Reproduce with `TEST_RUNNER_GRAPH_INSPECTION_PERF=1` and `-only-testing:GraphTests/InspectionPerformanceTests`.

Build and test commands:

```sh
xcodegen generate
xcodebuild build -project Graph.xcodeproj -scheme Graph -configuration Debug \
  -destination 'platform=macOS' -derivedDataPath build/DerivedData CODE_SIGNING_ALLOWED=NO
xcodebuild test -project Graph.xcodeproj -scheme Graph -configuration Debug \
  -destination 'platform=macOS' -derivedDataPath build/DerivedData CODE_SIGNING_ALLOWED=NO
```

| Verification run | Result |
|---|---|
| Baseline app build | Succeeded |
| Final feature suite, including performance/cancellation/cache probes | **43 tests passed, 0 failed, 0 skipped**; 46.2 s; xcodebuild exit 0 |
| Full regression suite | **640 cases: 592 passed, 47 skipped, 1 failed test with 2 failed assertions**; 305.6 s; xcodebuild exit 65 |
| Whitespace check | `git diff --check` passed |

The final feature suite ran after the last cancellation/validation refinements and added two focused probes beyond the full-suite run. The full regression suite is **not green**: its only failing test was the existing `AskpassTests.testSSHHostKeyAndPassphraseEndToEnd`. No assertion or test was disabled to produce a passing result.

Local logs: [feature suite](/Users/duongductrong/Developer/Graph/build/git-visual-final-feature-tests.log), [full regression](/Users/duongductrong/Developer/Graph/build/git-visual-final-full-tests.log), [SSH diagnostic](/Users/duongductrong/Developer/Graph/build/git-visual-ssh-diagnostic.log). Logs and `.xcresult` bundles are local ignored artifacts under `build/`.

## Remaining verification

- Git 2.39/2.46 binaries and macOS 14 runtime checks require additional environments.
- Production monorepo, VoiceOver user testing and broader accessibility/appearance smoke remain release follow-ups.
- SSH askpass remains a regression gate blocker. Its local system-sshd fixture timed out after 30 s with zero prompts. Verbose SSH reached `SSH2_MSG_KEXINIT sent` without receiving the server response; sshd also logged a BSM `UNKNOWN` lookup error. An independent Git/SSH diagnostic timed out as well. The underlying cause on this host remains unresolved; production SSH behavior and the original test assertions were left unchanged.
- M2–M4 (phases 05–08) remain unimplemented. The M1 release gate requires resolving or independently classifying the SSH failure and completing the runtime matrix above.
