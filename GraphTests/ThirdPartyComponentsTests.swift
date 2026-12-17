import XCTest
@testable import Graph

/// The About pane's third-party notices must not fall behind what the project links.
final class ThirdPartyComponentsTests: XCTestCase {
    private let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()

    /// `Package.resolved` identity → name in the catalogue.
    private let packages = [
        "GitKit": "GitKit",
        "Sparkle": "Sparkle",
        "SwiftTreeSitter": "SwiftTreeSitter",
        "TreeSitter": "tree-sitter",
        "TreeSitterSwift": "tree-sitter-swift",
        "TreeSitterTypeScript": "tree-sitter-typescript",
    ]

    func testEveryResolvedPackageIsListedAtItsVersion() throws {
        let url = root.appendingPathComponent("Graph.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved")
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        // Version 1 nests the pins under `object`; later versions do not.
        let pins = try XCTUnwrap((json["object"] as? [String: Any] ?? json)["pins"] as? [[String: Any]])
        XCTAssertFalse(pins.isEmpty)
        for pin in pins {
            let location = try XCTUnwrap(pin["repositoryURL"] as? String ?? pin["location"] as? String)
            let normalizedURL = location.replacingOccurrences(of: ".git", with: "")
            let version = try XCTUnwrap((pin["state"] as? [String: Any])?["version"] as? String)
            let component = ThirdPartyComponent.all.first {
                $0.url.absoluteString.caseInsensitiveCompare(normalizedURL) == .orderedSame
            }
            XCTAssertNotNil(component, "\(location) is missing from ThirdPartyComponent.all")
            XCTAssertEqual(component?.version, version, "version of \(location)")
        }
    }

    func testEveryVendoredPackageIsListed() throws {
        let vendored = try FileManager.default.contentsOfDirectory(atPath: root.appendingPathComponent("Vendor").path)
            .filter { !$0.hasPrefix(".") }
        for folder in vendored {
            let license = try String(contentsOf: root.appendingPathComponent("Vendor/\(folder)/LICENSE"), encoding: .utf8)
            let provenance = root.appendingPathComponent("Vendor/\(folder)/UPSTREAM.json")
            if FileManager.default.fileExists(atPath: provenance.path) {
                let pin = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: provenance)) as? [String: Any])
                let name = try XCTUnwrap(pin["name"] as? String)
                let component = try XCTUnwrap(ThirdPartyComponent.all.first { $0.name == name }, name)
                XCTAssertEqual(component.version, pin["version"] as? String)
                XCTAssertEqual(component.license, pin["license"] as? String)
                let additional = try (pin["additional_licenses"] as? [String: String] ?? [:]).keys.sorted().map {
                    try String(contentsOf: root.appendingPathComponent("Vendor/\(folder)/\($0)"), encoding: .utf8)
                }
                XCTAssertEqual(normalized(component.licenseText), normalized(([license] + additional).joined(separator: "\n\n")))
                XCTAssertEqual((pin["sha256"] as? String)?.count, 64)
                continue
            }
            // The manifest's header comment records what was copied: "(v1.2.3, MIT)".
            let manifest = try String(contentsOf: root.appendingPathComponent("Vendor/\(folder)/Package.swift"), encoding: .utf8)
            let tag = try XCTUnwrap(manifest.range(of: #"\(v[0-9.]+,"#, options: .regularExpression), folder)
            let version = String(manifest[tag].dropFirst(2).dropLast())
            let name = folder.replacingOccurrences(of: "TreeSitter", with: "tree-sitter-").lowercased()
            let component = ThirdPartyComponent.all.first { $0.name == name }
            XCTAssertNotNil(component, "\(folder) is missing from ThirdPartyComponent.all")
            XCTAssertEqual(component?.version, version, "version of \(folder)")
            XCTAssertEqual(component.map { normalized($0.licenseText) }, normalized(license), "licence of \(folder)")
        }
    }

    func testEveryLicenseTextIsAlsoInTheDocument() throws {
        let document = try ["docs/THIRD_PARTY_LICENSES.md", "docs/GRAMMAR_LICENSES.md",
                            "docs/licenses/Mermaid.txt", "docs/licenses/GitKit.txt", "docs/licenses/libgit2.txt"].map {
            normalized(try String(contentsOf: root.appendingPathComponent($0), encoding: .utf8))
        }.joined(separator: " ")
        for component in ThirdPartyComponent.all {
            XCTAssertFalse(component.licenseText.isEmpty, component.name)
            XCTAssertTrue(document.contains(normalized(component.licenseText)), component.name)
        }
    }

    func testGrammarPinsMatchVendoredProvenance() throws {
        let pins = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf:
            root.appendingPathComponent("scripts/syntax/grammars.json"))) as? [[String: Any]])
        XCTAssertEqual(pins.count, ThirdPartyComponent.bundledGrammars.count)
        for pin in pins {
            let module = try XCTUnwrap(pin["module"] as? String)
            let metadata = try Data(contentsOf: root.appendingPathComponent("Vendor/\(module)/UPSTREAM.json"))
            let actual = try JSONSerialization.jsonObject(with: metadata)
            XCTAssertEqual(try JSONSerialization.data(withJSONObject: pin, options: [.sortedKeys]),
                           try JSONSerialization.data(withJSONObject: actual, options: [.sortedKeys]), module)
        }
        XCTAssertEqual(Set(ThirdPartyComponent.all.map(\.id)).count, ThirdPartyComponent.all.count)
    }

    private func normalized(_ text: String) -> String {
        text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }
}
