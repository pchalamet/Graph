import Foundation

/// Languages shipped with Graph. Detection metadata is shared by file diffs and embedded code.
enum SyntaxLanguage: String, CaseIterable, Sendable {
    case swift
    case python
    case typescript
    case tsx
    case javascript
    case c
    case cpp
    case csharp
    case go
    case rust
    case java
    case kotlin
    case ruby
    case php
    case lua
    case bash
    case html
    case css
    case json
    case yaml
    case toml
    case xml
    case sql
    case markdown
    case dockerfile
    case objectiveC
    case dart
    case hcl
    case make
    case cmake
    case scala
    case markdownInline

    struct Definition: Sendable {
        let title: String
        let extensions: [String]
        var filenames: [String] = []
        var aliases: [String] = []
    }

    static let definitions: [SyntaxLanguage: Definition] = [
        .swift: Definition(title: "Swift", extensions: ["swift"], filenames: [], aliases: []),
        .python: Definition(title: "Python", extensions: ["py", "pyi", "pyw"], filenames: [], aliases: ["python3", "python2"]),
        .typescript: Definition(title: "TypeScript", extensions: ["ts", "mts", "cts"], filenames: [], aliases: []),
        .tsx: Definition(title: "TSX", extensions: ["tsx"], filenames: [], aliases: []),
        .javascript: Definition(title: "JavaScript / JSX", extensions: ["js", "jsx", "mjs", "cjs"], filenames: [], aliases: ["javascript", "node", "nodejs"]),
        .c: Definition(title: "C", extensions: ["c", "h"], filenames: [], aliases: []),
        .cpp: Definition(title: "C++", extensions: ["cpp", "cc", "cxx", "c++", "hpp", "hh", "hxx", "h++"], filenames: [], aliases: ["c++"]),
        .csharp: Definition(title: "C#", extensions: ["cs", "csx"], filenames: [], aliases: ["c-sharp", "c#"]),
        .go: Definition(title: "Go", extensions: ["go"], filenames: [], aliases: ["golang"]),
        .rust: Definition(title: "Rust", extensions: ["rs"], filenames: [], aliases: []),
        .java: Definition(title: "Java", extensions: ["java"], filenames: [], aliases: []),
        .kotlin: Definition(title: "Kotlin", extensions: ["kt", "kts"], filenames: [], aliases: []),
        .ruby: Definition(title: "Ruby", extensions: ["rb", "rake", "gemspec"], filenames: ["Gemfile", "Rakefile", "Brewfile", "Podfile", "Fastfile"], aliases: []),
        .php: Definition(title: "PHP", extensions: ["php", "phtml", "php3", "php4", "php5", "php7"], filenames: [], aliases: []),
        .lua: Definition(title: "Lua", extensions: ["lua"], filenames: [], aliases: []),
        .bash: Definition(title: "Shell", extensions: ["sh", "bash", "zsh", "ksh"], filenames: [".bashrc", ".bash_profile", ".bash_login", ".zshrc", ".zprofile", ".zshenv", ".profile", ".env"], aliases: ["shell", "sh", "zsh"]),
        .html: Definition(title: "HTML", extensions: ["html", "htm"], filenames: [], aliases: []),
        .css: Definition(title: "CSS", extensions: ["css"], filenames: [], aliases: []),
        .json: Definition(title: "JSON", extensions: ["json", "jsonc", "jsonl", "ndjson", "ipynb"], filenames: [".babelrc", ".eslintrc", ".prettierrc"], aliases: ["jsonc"]),
        .yaml: Definition(title: "YAML", extensions: ["yaml", "yml"], filenames: [], aliases: []),
        .toml: Definition(title: "TOML", extensions: ["toml"], filenames: ["Cargo.lock", "Pipfile", "poetry.lock", "uv.lock"], aliases: []),
        .xml: Definition(title: "XML", extensions: ["xml", "svg", "xsd", "xsl", "xslt", "plist", "storyboard", "xib", "entitlements", "csproj", "props", "targets"], filenames: [], aliases: []),
        .sql: Definition(title: "SQL", extensions: ["sql"], filenames: [], aliases: []),
        .markdown: Definition(title: "Markdown", extensions: ["md", "markdown", "mdown", "mkd"], filenames: [], aliases: ["md"]),
        .dockerfile: Definition(title: "Dockerfile", extensions: ["dockerfile"], filenames: ["Dockerfile", "Containerfile"], aliases: ["docker"]),
        .objectiveC: Definition(title: "Objective-C", extensions: ["m", "mm"], filenames: [], aliases: ["objc", "objective-c"]),
        .dart: Definition(title: "Dart", extensions: ["dart"], filenames: [], aliases: []),
        .hcl: Definition(title: "HCL / Terraform", extensions: ["hcl", "tf", "tfvars"], filenames: [], aliases: ["terraform"]),
        .make: Definition(title: "Make", extensions: ["mk", "mak"], filenames: ["Makefile", "GNUmakefile"], aliases: ["makefile"]),
        .cmake: Definition(title: "CMake", extensions: ["cmake"], filenames: ["CMakeLists.txt"], aliases: []),
        .scala: Definition(title: "Scala", extensions: ["scala", "sc", "sbt"], filenames: [], aliases: []),
        .markdownInline: Definition(title: "Markdown inline", extensions: [], filenames: [], aliases: ["markdown_inline"]),
    ]

    static let supported: [SyntaxLanguage] = allCases.filter { $0 != .markdownInline }

    private static let extensions: [String: SyntaxLanguage] = Dictionary(uniqueKeysWithValues:
        allCases.flatMap { language in definitions[language]!.extensions.map { ($0, language) } })
    private static let filenames: [String: SyntaxLanguage] = Dictionary(uniqueKeysWithValues:
        allCases.flatMap { language in definitions[language]!.filenames.map { ($0.lowercased(), language) } })

    /// Full filenames take priority over suffixes; shebangs cover extensionless scripts.
    static func detect(path: String, firstLine: String? = nil) -> SyntaxLanguage? {
        let filename = (path as NSString).lastPathComponent.lowercased()
        if let language = filenames[filename] { return language }
        if filename.hasPrefix("dockerfile.") || filename.hasPrefix("containerfile.") { return .dockerfile }
        if filename.hasPrefix("makefile.") { return .make }
        let ext = (path as NSString).pathExtension
        if ext == "C" { return .cpp }
        if let language = extensions[ext.lowercased()] { return language }
        guard let firstLine, firstLine.hasPrefix("#!") else { return nil }
        var words = firstLine.dropFirst(2).split(whereSeparator: { $0 == " " || $0 == "\t" }).map(String.init)
        guard !words.isEmpty else { return nil }
        if (words[0] as NSString).lastPathComponent == "env" {
            words.removeFirst()
            while let word = words.first, word.hasPrefix("-") || word.contains("=") { words.removeFirst() }
        }
        guard let executable = words.first else { return nil }
        let interpreter = (executable as NSString).lastPathComponent.lowercased()
        if interpreter.hasPrefix("python") { return .python }
        switch interpreter {
        case "bash", "sh", "zsh", "ksh", "dash": return .bash
        case "node", "nodejs", "bun", "deno": return .javascript
        case "ruby": return .ruby
        case "php": return .php
        case "lua", "luajit": return .lua
        case "swift": return .swift
        default: return nil
        }
    }

    /// Resolves fenced-code labels and injection language names without guessing from content.
    static func named(_ name: String) -> SyntaxLanguage? {
        let name = name.lowercased()
        return allCases.first { language in
            language.rawValue.lowercased() == name || definitions[language]!.aliases.contains(name)
        } ?? extensions[name]
    }
}
