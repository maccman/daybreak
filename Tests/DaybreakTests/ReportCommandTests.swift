import DaybreakCore
import Foundation
import Testing

@testable import Daybreak

private struct CommandFixture {
    let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    var delivery: ReportCommand {
        ReportCommand(
            home: home,
            command: home.appendingPathComponent("Applications/Daybreak Preview.app/Contents/Resources/daybreak"))
    }
    func installHelper(_ script: String) throws {
        let command = delivery.command
        try FileManager.default.createDirectory(
            at: command.deletingLastPathComponent(), withIntermediateDirectories: true)
        try ("#!/bin/bash\nset -eu\n" + script).write(to: command, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: command.path)
    }
    func cleanup() { try? FileManager.default.removeItem(at: home) }
}

@Test func reportCommandProtectsOtherLinksAndExecutables() async throws {
    let fixture = CommandFixture()
    defer { fixture.cleanup() }
    let delivery = fixture.delivery
    #expect(delivery.status == .unavailable)
    try fixture.installHelper("exit 1")
    #expect(delivery.status == .missing)
    await #expect(throws: Problem.self) { try await delivery.sendTest() }
    try delivery.install()
    #expect(delivery.status == .installed)
    await #expect(throws: Problem.self) { try await delivery.sendTest() }

    let manager = FileManager.default
    try manager.removeItem(at: delivery.link)
    let other = fixture.home.appendingPathComponent("Applications/Daybreak.app/Contents/Resources/daybreak")
    try manager.createSymbolicLink(at: delivery.link, withDestinationURL: other)
    #expect(delivery.status == .other(other.path))
    #expect(throws: Problem.self) { try delivery.install(replacing: "/different.app/Contents/Resources/daybreak") }
    #expect(throws: Problem.self) { try delivery.install() }
    try delivery.install(replacing: other.path)
    #expect(delivery.status == .installed)
    try manager.removeItem(at: delivery.link)
    try Data("Existing command".utf8).write(to: delivery.link)
    #expect(delivery.status == .occupied)
    #expect(throws: Problem.self) { try delivery.install(replacing: other.path) }
    #expect(try String(contentsOf: delivery.link, encoding: .utf8) == "Existing command")
}

@Test @MainActor func testDeliveryVerifiesTheExactEventInTheReceivingInbox() async throws {
    let fixture = CommandFixture()
    defer { fixture.cleanup() }
    let delivery = fixture.delivery
    try fixture.installHelper(
        #"""
        [[ "$0" == "$HOME/.local/bin/daybreak" && "$1" == notify ]]
        while [[ "$1" != --id ]]; do shift; done
        dir="$HOME/Inbox/Reports"
        mkdir -p "$dir"
        echo "{\"agent\":\"Daybreak\",\"source\":\"Local\",\"thread\":\"setup\",\"event\":\"$2\",\"attention\":\"fyi\",\"title\":\"Test\",\"body\":\"Received\",\"date\":100}" > "$dir/notice-$2.json"
        """#)
    try delivery.install()
    let model = Model(folder: fixture.home.appendingPathComponent("Inbox"))
    defer { model.stop() }
    try await model.testDelivery(using: delivery)
    let report = try #require(model.db.items.first { $0.isNotification })
    #expect(report.bucket == .inbox && report.posts.count == 1)
    try fixture.installHelper("exit 0")
    await #expect(throws: Problem.self) { try await model.testDelivery(using: delivery) }
    #expect(model.lookup(report.id)?.posts.count == 1)
}

@Test func inboxSetupLinksOnlyThisCLIAndInstallsOnlyTheSelectedInboxSkill() throws {
    let fixture = CommandFixture()
    defer { fixture.cleanup() }
    try fixture.installHelper("exit 0")
    let command = fixture.delivery
    let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent()
    let library = SkillLibrary(
        source: root.appendingPathComponent("Resources/Skills"),
        destination: fixture.home.appendingPathComponent(".agents/skills"), support: fixture.home)
    let initial = library.inspect(.inbox)
    #expect(throws: Problem.self) { try command.installInbox(library.inspect(.mail), from: library) }
    #expect(command.status == .missing)
    try command.installInbox(initial, from: library)
    #expect(command.status == .installed)
    #expect(library.scan().filter { $0.status == .current }.map(\.skill) == [.inbox])
    #expect(!FileManager.default.fileExists(atPath: fixture.home.appendingPathComponent(".claude").path))
    try command.installInbox(library.inspect(.inbox), from: library)
    try FileManager.default.removeItem(at: command.link)
    try Data("Local edit".utf8).write(to: initial.target)
    let edited = library.inspect(.inbox)
    #expect(throws: Problem.self) { try command.installInbox(edited, from: library) }
    #expect(command.status == .missing)
    try Data("Later edit".utf8).write(to: initial.target)
    #expect(throws: Problem.self) { try command.installInbox(edited, from: library, overwrite: true) }
    let changed = library.inspect(.inbox)
    try Data("Custom CLI".utf8).write(to: command.link)
    #expect(throws: Problem.self) { try command.installInbox(changed, from: library, overwrite: true) }
    #expect(try String(contentsOf: initial.target, encoding: .utf8) == "Later edit")
    try FileManager.default.removeItem(at: command.link)
    try command.installInbox(changed, from: library, overwrite: true)
    #expect(command.status == .installed && library.inspect(.inbox).status == .current)
    let backups = try FileManager.default.contentsOfDirectory(at: library.backups, includingPropertiesForKeys: nil)
    let backup = try #require(backups.first?.appendingPathComponent("daybreak-inbox/SKILL.md"))
    #expect(try String(contentsOf: backup, encoding: .utf8) == "Later edit")
}
