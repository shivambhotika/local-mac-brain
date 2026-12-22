import Foundation
import Testing
@testable import Engine

@Test("SmartSpaces built-in matching filters urgent docs and PDFs accurately")
func smartSpaceMatching() {
    let onTheGo = SmartSpace.builtIns.first { $0.id == "on-the-go" }!
    let pdfs = SmartSpace.builtIns.first { $0.id == "pdfs" }!
    let now = Date().timeIntervalSince1970

    #expect(onTheGo.matches(fileName: "1Password Emergency Kit.pdf", ext: "pdf", previewText: nil, modifiedAt: now))
    #expect(!onTheGo.matches(fileName: "ui.cpp", ext: "cpp", previewText: "int main()", modifiedAt: now))
    #expect(pdfs.matches(fileName: "Invoice.pdf", ext: "pdf", previewText: nil, modifiedAt: now))
    #expect(!pdfs.matches(fileName: "Notes.md", ext: "md", previewText: nil, modifiedAt: now))
}

@Test("VisualTagger classifies dominant color buckets cleanly")
func visualTaggerColorBuckets() {
    #expect(VisualTagger.colorName(r: 0.9, g: 0.1, b: 0.1) == "red")
    #expect(VisualTagger.colorName(r: 0.1, g: 0.8, b: 0.2) == "green")
    #expect(VisualTagger.colorName(r: 0.1, g: 0.3, b: 0.9) == "blue")
    #expect(VisualTagger.colorName(r: 0.05, g: 0.05, b: 0.05) == "dark")
    #expect(VisualTagger.colorName(r: 0.95, g: 0.95, b: 0.95) == "light")
}

@Test("IndexingPriority ranks urgent on-the-go docs above agent code and bulk")
func indexingPriorityOrdering() {
    let now = Date().timeIntervalSince1970
    let old = now - 90 * 86_400
    let urgent = IndexingPriority.jobPriority(forPath: "/Users/me/Documents/1Password Emergency Kit.pdf", modifiedAt: old, now: now)
    let code = IndexingPriority.jobPriority(forPath: "/Users/me/Developer/app/main.swift", modifiedAt: old, now: now)
    let bulk = IndexingPriority.jobPriority(forPath: "/Users/me/Downloads/archive.zip", modifiedAt: old, now: now)
    #expect(urgent > code)
    #expect(code > bulk)
}
