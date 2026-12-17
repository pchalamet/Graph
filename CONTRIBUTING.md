# Contributing to Graph

Graph welcomes bug reports, feature ideas, documentation improvements, testing, and code changes. Contributions are made under the [BSD 3-Clause License](LICENSE). Everyone participating in the project is expected to follow the [Code of Conduct](CODE_OF_CONDUCT.md).

## Open an issue

Search [issues](https://github.com/duongductrong/Graph/issues?q=is%3Aissue) and [pull requests](https://github.com/duongductrong/Graph/pulls?q=is%3Apr) for related work. Use the [issue chooser](https://github.com/duongductrong/Graph/issues/new/choose) to report a bug, suggest a feature, flag a documentation issue, or ask a usage question. For bugs, include the Graph and macOS versions, clear reproduction steps, and a small public example if the issue depends on repository history or state. Remove secrets, private remote URLs, and private repository content from anything you attach.

For suspected vulnerabilities, follow the [private reporting instructions](SECURITY.md).

## Set up the project

Use macOS 14 or later to run Graph. To build it, install Git and Xcode 26 or later. Install [XcodeGen](https://github.com/yonaskolb/XcodeGen) to regenerate the project after configuration changes. Use [Bun](https://bun.sh/) for website work.

Fork Graph on GitHub, then clone your fork and create a topic branch from upstream `master`. Replace `YOUR_GITHUB_USERNAME` with your login.

```sh
git clone https://github.com/YOUR_GITHUB_USERNAME/Graph.git
cd Graph
git remote add upstream https://github.com/duongductrong/Graph.git
git fetch upstream
git switch --no-track -c fix/clear-description upstream/master
xcodegen generate
```

Open `Graph.xcodeproj` and select the `Graph` scheme. Edit `project.yml` and regenerate the project when changing target or build configuration. Include changes to the tracked project file when generation updates it. See the [architecture guide](docs/ARCHITECTURE.md) for the feature-first layout and the [design system](docs/DESIGN_SYSTEM.md) for UI conventions.

## Validate your change

Run the checks relevant to the change from the repository root. For app changes, build and run the tests.

```sh
make build
make test
```

Both commands use ad hoc signing. The Release app is in `build/local/Build/Products/Release/Graph.app`. Tests use a separate Debug build.

For release tooling, run `./release test`. For website changes, build before typechecking so TanStack can generate the route types.

```sh
(cd www && bun install --frozen-lockfile && bun run build && bun run typecheck)
```

For user-facing behavior, describe how you exercised the workflow on macOS. Use a disposable repository for manual checks that modify Git history or discard changes. Add a regression test when applicable and update the documentation if behavior changes.

When changing dependencies, preserve upstream license files in [`Vendor/`](Vendor/), update the app's [license notices](Graph/Core/Licenses/), and keep the [third-party notices](docs/THIRD_PARTY_LICENSES.md) current.

## Open a pull request

1. Discuss substantial changes in an issue before implementation so the scope is clear.
2. Keep the diff focused and use a short, imperative commit message.
3. Push the topic branch to your fork and open a pull request against `duongductrong/Graph:master`. A draft PR is welcome while work is in progress.
4. Explain what changed and why, link related issues, and record the checks you ran. Include screenshots or a short recording when they help review a UI change.
5. Check the [CI results](https://github.com/duongductrong/Graph/actions/workflows/ci.yml) on the pull request and address review feedback.
