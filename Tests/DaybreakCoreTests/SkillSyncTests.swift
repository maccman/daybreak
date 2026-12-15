import Foundation
import Testing

@testable import DaybreakCore

private struct LibraryFixture {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    var source: URL { root.appendingPathComponent("Bundled") }
    var target: URL { root.appendingPathComponent(".agents/skills") }
    var support: URL { root.appendingPathComponent("App Support") }
    var library: SkillLibrary { SkillLibrary(source: source, destination: target, support: support) }
    init() throws {
        for skill in InboxSkill.allCases { try bundle(skill, text: "Version 1") }
    }
    func bundle(_ skill: InboxSkill, text: String) throws {
        let folder = source.appendingPathComponent(skill.id)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try "---\nname: \(skill.id)\n---\n\(text)".write(
            to: folder.appendingPathComponent("SKILL.md"), atomically: true, encoding: .utf8)
    }
    func cleanup() { try? FileManager.default.removeItem(at: root) }
}

@Test func installAndUpdateSkills() throws {
    let fixture = try LibraryFixture()
    defer { fixture.cleanup() }
    let library = fixture.library
    #expect(library.scan().allSatisfy { $0.status == .missing })
    let backup = try library.sync(library.scan())
    #expect(backup == nil)
    #expect(library.scan().allSatisfy { $0.status == .current })
    let item = library.inspect(.scheduled)
    let original = try Data(contentsOf: item.target)
    let neighbor = item.target.deletingLastPathComponent().appendingPathComponent("my-notes.md")
    try Data("Mine".utf8).write(to: neighbor)
    try fixture.bundle(.scheduled, text: "Version 2")
    #expect(library.inspect(.scheduled).status == .outdated)
    #expect(throws: Problem.self) { try library.sync(library.scan()) }
    #expect(try Data(contentsOf: item.target) == original)
    let overwritten = try library.sync(library.scan(), overwrite: true)
    let saved = try #require(overwritten)
    #expect(try Data(contentsOf: saved.appendingPathComponent("\(item.id)/SKILL.md")) == original)
    #expect(try String(contentsOf: neighbor, encoding: .utf8) == "Mine")
    #expect(library.inspect(.scheduled).status == .current)
    #expect(try Data(contentsOf: item.target) != original)
    #expect(try library.sync(library.scan()) == nil)
}

@Test func protectUnknownAndNewlyEditedFiles() throws {
    let fixture = try LibraryFixture()
    defer { fixture.cleanup() }
    let library = fixture.library
    let target = library.inspect(.notify).target
    try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
    try Data("My own skill".utf8).write(to: target)
    let initial = library.inspect(.notify)
    #expect(initial.status == .different)
    #expect(throws: Problem.self) { try library.sync([initial]) }
    try library.sync([initial], overwrite: true)
    try Data("edit".utf8).write(to: target)
    let edited = library.inspect(.notify)
    #expect(edited.status == .edited)
    try Data("second edit".utf8).write(to: target)
    #expect(throws: Problem.self) { try library.sync([edited], overwrite: true) }
    #expect(try String(contentsOf: target, encoding: .utf8) == "second edit")
    let snapshot = library.inspect(.notify)
    try fixture.bundle(.notify, text: "another bundle")
    #expect(throws: Problem.self) { try library.sync([snapshot], overwrite: true) }
}

@Test func separateDestinationsAndSkipLinks() throws {
    let fixture = try LibraryFixture()
    defer { fixture.cleanup() }
    let other = SkillLibrary(
        source: fixture.source, destination: fixture.root.appendingPathComponent(".claude/skills"),
        support: fixture.support)
    let first = fixture.library.inspect(.decision)
    try fixture.library.sync([first])
    #expect(other.inspect(.decision).status == .missing)
    #expect(throws: Problem.self) { try other.sync([first], overwrite: true) }
    let fm = FileManager.default
    try fm.createDirectory(at: other.destination, withIntermediateDirectories: true)
    try fm.createSymbolicLink(
        at: other.inspect(.decision).target.deletingLastPathComponent(),
        withDestinationURL: first.target.deletingLastPathComponent())
    #expect(other.inspect(.decision).status == .blocked)
    let link = other.inspect(.notify).target
    try fm.createDirectory(at: link.deletingLastPathComponent(), withIntermediateDirectories: true)
    try fm.createSymbolicLink(at: link, withDestinationURL: fixture.root.appendingPathComponent("nonexistent"))
    #expect(other.inspect(.notify).status == .blocked)
    #expect(throws: Problem.self) { try other.sync(other.scan(), overwrite: true) }
    #expect(fixture.library.inspect(.decision).status == .current)
}

@Test func actualBundledSkillsAreDiscoverable() throws {
    let fixture = try LibraryFixture()
    defer { fixture.cleanup() }
    let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent()
    let library = SkillLibrary(
        source: root.appendingPathComponent("Resources/Skills"), destination: fixture.target, support: fixture.support)
    try library.sync(library.scan())
    #expect(library.scan().allSatisfy { $0.status == .current })
}
