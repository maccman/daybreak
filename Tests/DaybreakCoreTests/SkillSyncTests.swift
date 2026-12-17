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
        let url =
            skill == .legacyDecision
            ? source.appendingPathComponent("daybreak-decision.md") : folder.appendingPathComponent("SKILL.md")
        try "---\nname: \(skill.id)\n---\n\(text)".write(to: url, atomically: true, encoding: .utf8)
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
    let first = fixture.library.inspect(.mail)
    try fixture.library.sync([first])
    #expect(other.inspect(.mail).status == .missing)
    #expect(throws: Problem.self) { try other.sync([first], overwrite: true) }
    let fm = FileManager.default
    try fm.createDirectory(at: other.destination, withIntermediateDirectories: true)
    try fm.createSymbolicLink(
        at: other.inspect(.mail).target.deletingLastPathComponent(),
        withDestinationURL: first.target.deletingLastPathComponent())
    #expect(other.inspect(.mail).status == .blocked)
    let link = other.inspect(.notify).target
    try fm.createDirectory(at: link.deletingLastPathComponent(), withIntermediateDirectories: true)
    try fm.createSymbolicLink(at: link, withDestinationURL: fixture.root.appendingPathComponent("nonexistent"))
    #expect(other.inspect(.notify).status == .blocked)
    #expect(throws: Problem.self) { try other.sync(other.scan(), overwrite: true) }
    #expect(fixture.library.inspect(.mail).status == .current)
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

@Test func reportSyncLeavesInboxAndMailOptInAndUpdatesOnlyExistingDecisionShortcuts() throws {
    let fixture = try LibraryFixture()
    defer { fixture.cleanup() }
    let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent()
    let library = SkillLibrary(
        source: root.appendingPathComponent("Resources/Skills"), destination: fixture.target, support: fixture.support)
    #expect(library.scan().map(\.skill) == [.notify, .scheduled, .inbox, .mail])
    let legacy = library.inspect(.legacyDecision)
    #expect(!legacy.canSync)
    #expect(throws: Problem.self) { try library.sync([legacy]) }
    try library.sync(library.scan().filter { $0.skill.isReport })
    #expect(library.inspect(.notify).status == .current)
    #expect(library.inspect(.scheduled).status == .current)
    #expect(library.inspect(.inbox).status == .missing)
    #expect(library.inspect(.mail).status == .missing)
    #expect(!FileManager.default.fileExists(atPath: legacy.target.path))
    try FileManager.default.createDirectory(
        at: legacy.target.deletingLastPathComponent(), withIntermediateDirectories: true)
    let original = Data("My old decision workflow".utf8)
    try original.write(to: legacy.target)
    let alias = try #require(library.scan().first { $0.skill == .legacyDecision })
    #expect(alias.overwrites)
    #expect(throws: Problem.self) { try library.sync([alias]) }
    let backup = try #require(try library.sync([alias], overwrite: true))
    #expect(try Data(contentsOf: backup.appendingPathComponent("daybreak-decision/SKILL.md")) == original)
    #expect(try String(contentsOf: alias.target, encoding: .utf8).contains("daybreak-notify"))
    #expect(library.inspect(.legacyDecision).status == .current)
    #expect(library.scan().map(\.skill) == [.notify, .scheduled, .inbox, .mail])
}

@Test func inboxSkillCopiesOnlyBundledInstructionsAndProtectsLocalChanges() throws {
    let fixture = try LibraryFixture()
    defer { fixture.cleanup() }
    let library = fixture.library
    let inbox = library.inspect(.inbox)
    try library.sync([inbox])
    #expect(library.inspect(.inbox).status == .current)
    #expect(library.scan().filter { $0.skill != .inbox }.allSatisfy { $0.status == .missing })

    let custom = Data("My custom instructions".utf8)
    try custom.write(to: inbox.target)
    try fixture.bundle(.inbox, text: "Version 2")
    let edited = library.inspect(.inbox)
    #expect(edited.status == .edited)
    #expect(try SkillLibrary.inboxInstructions(in: fixture.source) == "Version 2")
    #expect(throws: Problem.self) { try library.sync([edited]) }
    try library.sync(library.scan().filter { $0.skill.isReport }, overwrite: true)
    #expect(try Data(contentsOf: inbox.target) == custom)

    let backup = try #require(try library.sync([edited], overwrite: true))
    #expect(try Data(contentsOf: backup.appendingPathComponent("daybreak-inbox/SKILL.md")) == custom)
    #expect(library.inspect(.inbox).status == .current)
    try fixture.bundle(.inbox, text: " ")
    #expect(throws: Problem.self) { try SkillLibrary.inboxInstructions(in: fixture.source) }
}
