import Foundation

/// An open-source project whose code ships inside Graph.
struct ThirdPartyComponent: Identifiable, Equatable {
    /// What Graph needs it for; the Licenses pane groups by this.
    enum Purpose: CaseIterable {
        case git, syntaxHighlighting, diagrams, updates
    }

    let name: String
    /// Nil for code that arrives inside another component and has no version of its own.
    let version: String?
    let license: String
    let summary: String
    let purpose: Purpose
    let url: URL
    let licenseText: String

    var id: String { name }
}

extension ThirdPartyComponent {
    /// Everything bundled with the app. Update it together with `Package.resolved`, `Vendor/` and
    /// `docs/THIRD_PARTY_LICENSES.md`; the tests compare them.
    static let all: [ThirdPartyComponent] = [
        ThirdPartyComponent(name: "GitKit", version: "2.22.0", license: "MIT",
                            summary: "Builds libgit2 from source for Swift.", purpose: .git,
                            url: URL(string: "https://github.com/Cocoanetics/GitKit")!,
                            licenseText: LicenseText.bundled("GitKit")),
        ThirdPartyComponent(name: "libgit2", version: "1.9.4", license: "GPLv2 with linking exception",
                            summary: "Reads local Git objects and the index.", purpose: .git,
                            url: URL(string: "https://github.com/libgit2/libgit2")!,
                            licenseText: LicenseText.bundled("libgit2")),
        ThirdPartyComponent(name: "tree-sitter", version: "0.25.10", license: "MIT",
                            summary: "The parser behind syntax highlighting.", purpose: .syntaxHighlighting,
                            url: URL(string: "https://github.com/tree-sitter/tree-sitter")!,
                            licenseText: LicenseText.treeSitter),
        ThirdPartyComponent(name: "SwiftTreeSitter", version: "0.10.0", license: "BSD-3-Clause",
                            summary: "Lets Swift code use tree-sitter.", purpose: .syntaxHighlighting,
                            url: URL(string: "https://github.com/tree-sitter/swift-tree-sitter")!,
                            licenseText: LicenseText.swiftTreeSitter),
        ThirdPartyComponent(name: "tree-sitter-swift", version: "0.7.4-with-generated-files", license: "MIT",
                            summary: "Swift grammar.", purpose: .syntaxHighlighting,
                            url: URL(string: "https://github.com/alex-pinkus/tree-sitter-swift")!,
                            licenseText: LicenseText.swiftGrammar),
        ThirdPartyComponent(name: "tree-sitter-typescript", version: "0.23.2", license: "MIT",
                            summary: "TypeScript and TSX grammars.", purpose: .syntaxHighlighting,
                            url: URL(string: "https://github.com/tree-sitter/tree-sitter-typescript")!,
                            licenseText: LicenseText.typeScriptGrammar),
        ThirdPartyComponent(name: "tree-sitter-javascript", version: "0.25.0", license: "MIT",
                            summary: "JavaScript grammar.", purpose: .syntaxHighlighting,
                            url: URL(string: "https://github.com/tree-sitter/tree-sitter-javascript")!,
                            licenseText: LicenseText.javaScriptGrammar),
        ThirdPartyComponent(name: "tree-sitter-python", version: "0.25.0", license: "MIT",
                            summary: "Python grammar.", purpose: .syntaxHighlighting,
                            url: URL(string: "https://github.com/tree-sitter/tree-sitter-python")!,
                            licenseText: LicenseText.pythonGrammar),
        ThirdPartyComponent(name: "Unicode / ICU headers", version: nil, license: "Unicode/ICU",
                            summary: "Text encoding helpers compiled into tree-sitter.", purpose: .syntaxHighlighting,
                            url: URL(string: "https://github.com/unicode-org/icu")!,
                            licenseText: LicenseText.unicode),
        ThirdPartyComponent(name: "Mermaid", version: "13.0.0", license: "MIT and others",
                            summary: "Renders diagrams in Markdown previews.", purpose: .diagrams,
                            url: URL(string: "https://github.com/mermaid-js/mermaid")!,
                            licenseText: LicenseText.bundled("Mermaid")),
        ThirdPartyComponent(name: "Sparkle", version: "2.10.1", license: "MIT and others",
                            summary: "Checks for and installs new versions of Graph.", purpose: .updates,
                            url: URL(string: "https://github.com/sparkle-project/Sparkle")!,
                            licenseText: LicenseText.sparkle),
    ] + bundledGrammars
}
