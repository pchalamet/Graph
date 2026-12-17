import SwiftUI

struct DiffSettingsView: View {
    @AppStorage(DiffPreferences.modeKey) private var mode = DiffPreferences.defaultMode
    @AppStorage(DiffPreferences.wrapLinesKey) private var wrapLines = DiffPreferences.defaultWrapLines
    @AppStorage(DiffPreferences.ignoreWhitespaceKey) private var ignoreWhitespace = DiffPreferences.defaultIgnoreWhitespace
    @AppStorage(SyntaxSettings.enabledKey) private var syntaxEnabled = true
    @AppStorage(MarkdownDocument.enabledKey) private var renderMarkdown = true

    var body: some View {
        Form {
            Section {
                ChoiceTiles(title: "Layout",
                            choices: DiffViewMode.allCases.map { Choice(value: $0, title: $0.title, symbol: $0.symbol) },
                            selection: $mode)
                Toggle(isOn: $wrapLines) {
                    SettingLabel("Wrap long lines", detail: "Folds long lines instead of scrolling sideways.")
                }
                Toggle(isOn: $ignoreWhitespace) {
                    SettingLabel("Ignore whitespace changes",
                                 detail: "Hides edits that only change spacing. Not applied on the Changes screen, so you can still stage parts of a file there.")
                }
            } header: {
                Text("When a Diff Opens")
            } footer: {
                Text("These are starting points for diffs you open next. The buttons under a diff change only that one.")
            }

            Section("Code") {
                Toggle(isOn: $renderMarkdown) {
                    SettingLabel("Render Markdown",
                                 detail: "Show formatted Markdown in file previews and commit messages. Diffs always show the source.")
                }
                Toggle(isOn: $syntaxEnabled) {
                    SettingLabel("Colour code by language",
                                 detail: "Highlights common programming languages, scripts, markup and configuration files. Unsupported files and very large content stay plain.")
                }
            }

            RestoreDefaultsSection(isDefault: isDefault) {
                mode = DiffPreferences.defaultMode
                wrapLines = DiffPreferences.defaultWrapLines
                ignoreWhitespace = DiffPreferences.defaultIgnoreWhitespace
                syntaxEnabled = true
                renderMarkdown = true
            }
        }
        .settingsPane()
    }

    private var isDefault: Bool {
        mode == DiffPreferences.defaultMode && wrapLines == DiffPreferences.defaultWrapLines
            && ignoreWhitespace == DiffPreferences.defaultIgnoreWhitespace && syntaxEnabled && renderMarkdown
    }
}
