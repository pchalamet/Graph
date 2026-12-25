# Graph Architecture

Graph is a native macOS Git client: SwiftUI, deployment target macOS 14, the system `git` CLI run
through `Process` (no sandbox, so it reads any repo with the user's credentials and ssh config).
The Xcode project is generated from `project.yml` by XcodeGen; folders are the source of truth, so
a new file needs no project edit. Run `xcodegen generate` after adding or moving files.

## Folder structure: by feature

```
Graph/
  App/            Entry point: GraphApp (scenes), AppState (recent repos), menu commands
  DesignSystem/   Tokens and surfaces: Palette, Typography, Metrics, Surface
  Components/     Views shared by 2+ features: AvatarView, FileStatusBadge, SideMarker, CanvasText
  Features/
    Repository/   Window shell, RepositoryStore, toolbar, toasts
    Welcome/      First window: recents, open folder, app mark
    Sidebar/      Workspace, branches, worktrees, remotes, tags, stashes
    History/      Commit graph, ref badges, commit inspector
    Changes/      Working copy, staging, commit composer, stash detail
    Diff/         Diff viewer, diff window, file history panel
    Merge/        Three-way conflict resolver
    MergePreview/ Read-only committed merge preview and validated handoff to Merge
    MergeReview/  Remerge patches and worktree-local AUTO_MERGE review
    Settings/     Settings window, one file per pane
    DesignSystem/ Living catalogue (Debug only)
  Core/           No UI. Git, Diff, Merge, Graph layout, AI, Avatars, third-party notices, Settings, Models, Formatting
  Resources/      Asset catalog
GraphTests/       Unit and workflow tests (Core + store)
Config/           Info.plist keys merged into the generated one (update feed and key)
scripts/release/  Release tooling, driven by ./release and .github/workflows/release.yml
docs/             DESIGN_SYSTEM.md, ARCHITECTURE.md, RELEASE_GUIDE.md
```

A feature folder holds everything for that screen: its views, its view model or session
(`DiffViewModel`, `MergeResolverModel`) and its private subviews. Look for a feature by what the
user sees, not by what kind of file it is.

## Layers and the dependency rule

```
App  →  Features  →  Components  →  DesignSystem
                 ↘        ↘
                  Core (Foundation only)
```

| Layer | May use | Must not |
|-------|---------|----------|
| `Core/` | Foundation | import SwiftUI/AppKit; know about any view |
| `DesignSystem/` | SwiftUI, `Core/Models` for semantic colours | use `Components/` or `Features/` |
| `Components/` | DesignSystem, `Core/Models` | use `Features/`; own state beyond view state |
| `Features/X` | Components, DesignSystem, Core, `Features/Repository` (the store) | reach into another feature's private views |
| `App/` | everything | hold feature logic |

The Debug-only catalogue (`Features/DesignSystem`) is the one exception to the feature-isolation rule: it renders `RefBadgeView` (History) and `ToastView` (Repository) to show them. Do not take it as precedent.

Git execution, parsing, merge inspection and graph layout in `Core/` use Foundation and non-UI
system libraries such as CryptoKit. Keep this logic independent of views and UI frameworks. If two
features need the same view, promote it to `Components/`; if they need the same logic, promote it to `Core/`.

## State

- `RepositoryStore` (`@MainActor @Observable`, in `Features/Repository`) owns one repository: the
  `GitRepository`, refs, commits, status, selection, toast, and every async action. One store per
  repository window; features read from it and call its actions.
- Feature-local state lives in the feature: `DiffViewModel`, `MergeResolverModel`, and `@State`
  in views. It is created by the view that needs it and discarded with it.
- `AppState.shared` is app-wide and small: recent repositories only.
- Git and parsing logic is in `Core/` as pure functions or value types (`DiffParser`,
  `ConflictParser`, `GraphLayout`, `HunkPatch`) so tests do not need a UI.

## Long lists

Lists that grow with the repository (commit graph, changed files, diff rows, reflog) are an `NSTableView`
behind `NSViewRepresentable`: recycled cells drawn with CoreGraphics, row heights that cost O(1)
(a wrapped diff row counts its columns, it lays out no text), and no SwiftUI inside rows. A hosting
view in scrolling content re-runs its view graph on every scroll frame because its window position
changed (hunk action bars alone took ~8 ms a frame), so row controls are AppKit: `GlassBackgroundView`
and `RowControlButton` in `Components/RowControls.swift`.

`ChangesPerfTests` times the changed-file list and the diff, including trackpad-like scrolling
(`smooth8pt` / `30pt` / `90pt` per frame, against the 8.3 ms budget of a 120 Hz display); run it with
`TEST_RUNNER_GRAPH_UI_PERF=1`. `ReflogPerfTests` does the same for the reflog entries and a 5,000-file commit.

### Branches and worktrees at scale

- Git returns a NUL after each ref record. `GitRepository.parseRefs` reads the byte fields,
  including the entire final worktree path. Keep Git's short-name disambiguation, tracking
  information and peeled tag targets when changing this query. Use Git's symbolic target
  to hide remote HEAD aliases while retaining direct refs with a `HEAD` suffix.
- Each full reload reads Git history afresh. For an unfiltered history the store can start log
  alongside refs. With at least 512 KiB of packed refs it can also read heads and tags separately
  from remotes, restoring Git's namespace order. Both queries use the same Git format and see
  the full repository for disambiguation. At 2 MiB of packed refs, Git also lists full remote
  names. With at least 12,000 names, three balanced groups of consecutive prefixes can run
  concurrently. If more than half of the names share one prefix, try grouping just
  that run one directory level deeper. Replace the parent with its children, preserving
  byte order. Flat or still skewed trees, more than 256 prefixes and argument lists
  over 16 KiB keep one remote query. Check all names in byte order before dropping
  symbolic HEAD records. A mismatch or failed partition triggers the sequential path.
  Manual refresh uses one canonical ref query.
- Bracket overlapping reads with checks of HEAD, packed and loose refs (including replace),
  shallow, grafts, local configuration and linked worktree HEAD and gitdir files. Ownership
  can change while all branch tips stay the same. A changed snapshot, an unsupported layout
  or more than 512 paths selects sequential reads of refs then log. Each sequential attempt
  checks up to 4,096 paths, including FETCH_HEAD and reftable manifests where available.
  On loose-ref overflow, compare Git's full names, object IDs and symbolic targets before
  and after instead. If metadata cannot be inspected, keep sequential reads and revalidate
  on focus. After two retries with continuing changes, keep the last published state and
  request a refresh. These checks cannot provide an atomic Git transaction. Never use them
  to skip log. Check reload generations and history settings before publishing.
- `RepositoryStore.reload` compares refs and builds `SidebarRefIndex` away from the main actor
  when refs or remotes change. Sidebar, switcher, batch selection, worktree creation, rebase and reflog share this snapshot.
  The index trades extra memory and initial sorting for fewer scans during interaction.
- The sidebar uses a SwiftUI lazy stack. Above 2,000 refs a cancellable worker filters a snapshot.
  Only the current repository, versions, expansion state and query can publish results.
  Each expanded section and remote branch group previews five items, with Show all / Show less
  controls. Filtering bypasses previews; Select All reveals the full list before selecting.
  Collapse and preview choices live in the repository session and survive tab switches.
  A cursor supports consecutive arrow presses. The branch switcher indexes by full ref name.
  Worktree, history, rebase and reflog pickers use a searchable lazy list above 100 entries.
  ASCII queries use byte search only when the candidate is ASCII too.
- Visible worktree rows share one status request per path and check version. At most two Git
  checks run per store. Rows appearing within 80 ms of a vertical scroll offset change wait
  80 ms before joining the queue, then check their version and cache again. Stationary rows
  and direct probes skip this delay. The last subscriber leaving drops queued work. An already running Git
  process retains its slot until exit. Only a current subscriber can publish a successful result.
  Reuse lasts two seconds and manual refresh or a changed list invalidates it. The open checkout
  uses the store's own status. Linked checks explicitly include untracked files. Each path
  owns an observable dirty flag so a completion invalidates only its own sidebar row.
- History groups labels only for loaded targets when refs outnumber commits. Local and remote
  badges are paired by branch name. Graph layout emits pass-through segments while looking
  for incoming lanes, then emits incoming and outgoing segments in paint order. Diff cells with hunk controls have a separate reuse identifier.

### Repeating the scale benchmarks

Run in a graphical macOS session with Xcode, Python 3, Git, several GB free and Graph's default
2,000-commit history limit. Close other heavy workloads. Use a local control repository with
a checked-out branch for the optional comparison.

    set -o pipefail
    ./scripts/perf/run.sh 2>&1 | tee /tmp/graph-scale.log
    ./scripts/perf/run.sh /absolute/path/to/local/repository
    grep -E '^(SCALE |CHECK |PERF |\*\* TEST)' /tmp/graph-scale.log

The script generates disposable repositories, optionally fetches local refs into a separate
checkout, and runs the selected Release XCTest cases serially with testability and GRAPH_PERF.
It removes the fixtures on exit. Build products and XCTest results remain under `build/Scale`.
The largest fixture has 100,000 commits, 100,000 tiny files, 5,000 changes, 5,000 local
branches, 45,000 remote branches, 10,000 tags and 100 linked worktrees (one full, 99 sparse).
It exercises ref count and UI size with a narrow history. Separate synthetic tests exercise layout and AppKit drawing with 2 to 512 lanes.

Compare the same machine, history limit and build configuration. Check the test exit status,
fixture counts and movement before interpreting times. SCALE reports milliseconds with nearest-rank
percentiles. A single firstStore sample measures completion of a new store with system caches in
their current state. dirtySweep explicitly visits every linked checkout without reuse. Picker
samples include creation, layout and closing. Filter timings include waiting for the new results.
Scrolling measures scripted layout and drawing steps. A second pass uses the screen display link
to compare the end of drawing with its target timestamp. Neither records physical presentation.
`openToArrow` hosts the sidebar and graph, reloads the store and checks a key-down and key-up
changed its selection. It excludes app launch. Footprint samples include the test host and caches.
`visible10` runs alongside a main checkout status including numstat with a stationary sidebar.
`stationary` times one uncached sparse row. `contended10` adds two more concurrent status reads.
`all100` queues all rows directly in a fresh store after all `visible10` samples. Focus and tab
tests use disposable repositories with 600 extra branches and require a Git version supporting
`git refs migrate --ref-format=reftable`.
`PROCESS worktreeStatus` marks successful process launches in GRAPH_PERF builds.
Set `TEST_RUNNER_GRAPH_SCALE_MATRIX=1` for the linked status flag comparison and four passes
over 0/40/80 ms delays with one and two workers. The middle two passes read the disposable
index repeatedly with F_NOCACHE. ROWS reports CPU idle percentage sampled before each case,
main status and completion times in worktree order. BEGIN and END delimit the fling processes.
REFCOST separates Git output collection from parsing. REMOTE separates Git name enumeration
from grouping and reports prefix counts. STATUSCOST times status and numstat.
Set `TEST_RUNNER_GRAPH_SCALE_MEMORY=1` for 12 open/close cycles instead of five, per-cycle
malloc statistics and a final request to release unused allocator pages outside the timings.
Set `TEST_RUNNER_GRAPH_SCALE_REUSE_WINDOW=1` to replace the hosting view in a single
window across cycles, and `TEST_RUNNER_GRAPH_SCALE_REVERSE=1` to draw 512 lanes first.
Use Instruments to verify presented frames, input latency and peak memory on a representative
production repository.

## Windows

`GraphApp` declares the tabbed Workspace window, Diff and Compare windows, and in Debug the Design
System window. `SettingsWindowController` owns the Settings window. Menu commands live in `App/`
and reach the active repository through `focusedSceneValue(\.repositoryStore)`.

### Git inspection sheets

Merge Preview and Merge Review are sheets owned by the `RepositoryStore` that opened them. Their feature-local observable models cancel tasks on close and use generation checks before publishing preview, blob or render results. Applying a preview calls that same store; it never looks up the currently active tab.

`GitRunner.runResult` returns status and separate stdout/stderr bytes. New inspections use bounded output (32 MiB by default), cancellation and timeouts; overflow fails the whole result instead of passing truncated bytes to a parser. Existing `run`/`runData` callers retain their success/throw and unrestricted-output contracts. Capabilities are cached and concurrent probes coalesced by the actual executable's resolved path, size and modification time.

`Core/Merge/MergeTreeParser` consumes NUL records from `merge-tree --write-tree -z --messages`. Status determines conflicts, including conflicts without stage entries. `GitObjectID` supports SHA-1 and SHA-256; `GitPath` preserves raw path bytes separately from display text. The preview resolves committed tips, fingerprints configuration and attributes, lets Git choose merge bases, and reads result-tree/stage objects lazily. Inspection sets `GIT_NO_LAZY_FETCH`; partial clones on older Git are rejected before object reads.

Apply requires a clean current branch, coordinates pending staging through `performIndexUpdate`, recomputes the preview, and revalidates its inputs and merge intent. It then runs normal `git merge` with the pinned source OID, preserving hooks and existing conflict recovery. Git remains authoritative if another process changes the repository between validation and execution. A preview may create unreachable Git objects, but does not write HEAD, refs, index, operation markers or working files.

`DiffRevision.tree` / `.blob` and `DiffSource.snapshots` represent object snapshots explicitly; tree IDs are never treated as commit IDs. The existing Diff window disables history, blame and write actions for these sources. Large snapshot diffs use Git over bounded, owned temporary bytes and remove that directory afterward; they never fall back to a working file or an unbounded in-process diff on Git failure.

`InspectionDocument` is a Foundation presentation value. `Components/SnapshotCodeView` and `SnapshotFileListView` recycle AppKit cells and share the existing `CanvasText` helpers. Preview alignment uses the Core diff engine below a file-size threshold; larger files show numbered snapshots with an explicit notice. Rendered rows and long lines are capped, while complete source/output copy and raw patch export remain available. These components have no dependency on `DiffViewModel` or `MergeResolverModel`.

Merge Review validates exactly two parents before `show --remerge-diff`. Its conservative adapter retains the original bytes and falls back to the complete raw patch for unknown metadata, quoted paths, malformed hunks or non-UTF-8 bytes. AUTO_MERGE is resolved through the current worktree, checked again after reading, and expires when the operation ends. Neither review source has stage, discard or resolve controls. Remerge output describes current Git machinery, not a historical recording of the user's edits.

## Releases and updates

`./release` (local) and `.github/workflows/release.yml` (CI) both call `scripts/release/release.sh`;
see `RELEASE_GUIDE.md`. `project.yml` holds the version, build number, update feed URL and Sparkle
public key, and the tooling writes the same values into the committed pbxproj. In the app,
`App/AppUpdater` wraps Sparkle and is off in Debug builds; `Core/Updates` decides whether a build can
update and which channel it follows.

## Adding a feature

1. Create `Features/<Name>/` with its root view.
2. Put feature-only models next to the view. Put git or parsing logic in `Core/<Area>/` with tests
   in `GraphTests/`.
3. Style with tokens only (`.appFont`, `Radius`, `Palette`, `Spacing`). See `DESIGN_SYSTEM.md`.
4. Add a section to the catalogue if the feature introduces a reusable view.
5. Run `xcodegen generate`, build, run the tests.

## Debug and launch helpers

| Variable | Effect |
|----------|--------|
| `GRAPH_OPEN_REPO=/path` | open a repository at launch |
| `GRAPH_OPEN_DESIGN_SYSTEM=1` | (Debug) open the catalogue at launch |
| `GRAPH_OPEN_SETTINGS=<pane>` | (Debug) open Settings on `general`, `history`, `diff`, `git`, `accounts`, `ai` or `about` |

```
open -n Graph.app --env GRAPH_OPEN_REPO=$PWD --env GRAPH_OPEN_DESIGN_SYSTEM=1
```

## Follow-ups

- Extract `Core/` into a local Swift package (as LensForMac does with `LensCore`). It needs
  `public` on every Core type, so it is a separate change.
- Drag-resizable graph columns; open folders from Finder/Dock; push/pull progress output; signing
  with a real team ID.
- Padding is still literal in most views. `Spacing` exists and the catalogue uses it; migrate
  call sites as they are touched.
