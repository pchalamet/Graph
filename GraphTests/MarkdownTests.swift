import SwiftUI
import XCTest
@testable import Graph

final class MarkdownTests: XCTestCase {
    func testDocumentBlocks() throws {
        let doc = try XCTUnwrap(MarkdownDocument("""
        # Title

        1. first
           - nested
        2. second

        > note

        ```swift
        let x = 1
        ```

        | Name | Value |
        | ---- | ----- |
        | a    | 42    |
        """))
        let blocks = doc.blocks
        XCTAssertEqual(blocks.count, 7)
        guard blocks.count == 7 else { return }
        XCTAssertEqual(blocks[0].heading, 1)
        XCTAssertEqual(String(blocks[0].text.characters), "Title")
        XCTAssertEqual(blocks[1...3].compactMap(\.marker), ["1.", "•", "2."])
        XCTAssertEqual(blocks[2].depth, 2)
        XCTAssertTrue(blocks[4].quoted)
        XCTAssertTrue(blocks[5].code)
        XCTAssertEqual(String(blocks[5].text.characters), "let x = 1")
        XCTAssertEqual(blocks[6].table.map { $0.map { String($0.characters) } }, [["Name", "Value"], ["a", "42"]])
    }

    @MainActor
    func testInspectorLayout() throws {
        let doc = try XCTUnwrap(MarkdownDocument("""
        # Release notes

        - **Fixed** a bug in `git log`
        - [Documentation](https://example.org)

        > Run the following command

        ```sh
        git log --oneline
        ```
        """))
        let renderer = ImageRenderer(content: MarkdownContent(document: doc).frame(width: 260))
        let image = try XCTUnwrap(renderer.nsImage)
        XCTAssertEqual(image.size.width, 260)
        XCTAssertGreaterThan(image.size.height, 80)
    }

    func testCommitSubjectAndTrailers() throws {
        let subject = try XCTUnwrap(MarkdownDocument("# Fix **login**", inline: true)?.blocks.first)
        XCTAssertEqual(String(subject.text.characters), "# Fix login")
        XCTAssertTrue(subject.text.runs.last?.inlinePresentationIntent?.contains(.stronglyEmphasized) == true)
        let trailers = "Fixes: #42\nRefs: #43\nReviewed-by: Sam"
        let body = try XCTUnwrap(MarkdownDocument(trailers)?.blocks.first)
        XCTAssertEqual(String(body.text.characters), trailers)
    }

    func testRepositoryContentIsInertExceptForSafeLinks() throws {
        let source = "[web](https://example.org) [local](file:///tmp/test) [app](graph://repo) ![alt](https://example.org/img)"
        let block = try XCTUnwrap(MarkdownDocument(source)?.blocks.first)
        XCTAssertEqual(block.text.runs.compactMap { $0.link?.absoluteString }, ["https://example.org"])
        XCTAssertTrue(block.text.runs.allSatisfy { $0.imageURL == nil })
        XCTAssertEqual(String(block.text.characters), "web local app alt")
        XCTAssertNil(MarkdownDocument(String(repeating: "a", count: MarkdownDocument.maxBytes + 1)))
    }
}
