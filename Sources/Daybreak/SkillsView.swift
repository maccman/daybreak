import AppKit
import DaybreakCore
import SwiftUI

private enum SkillFolder: String, CaseIterable {
    case agents = "Codex"
    case claude = "Claude Code"
    case custom = "Other folder"
}

extension InboxSkill {
    fileprivate var symbol: String {
        switch self {
        case .notify: "bell"
        case .scheduled: "calendar.badge.clock"
        case .decision: "checklist"
        case .mail: "envelope"
        }
    }
    fileprivate var summary: String {
        switch self {
        case .notify: "Send a single result to your inbox."
        case .scheduled: "Keep recurring reports together in one thread."
        case .decision: "Flag a blocker and ask for a decision."
        case .mail: "Answer team requests from an agent’s own mailbox."
        }
    }
}

struct SkillsView: View {
    var m: Model
    @AppStorage("skills.destination") private var folder: SkillFolder = .agents
    @AppStorage("skills.custom") private var custom = ""
    @State private var copies = [SkillCopy]()
    @State private var pending = [SkillCopy]()
    @State private var backupAvailable = false
    @State private var cli: LinkStatus = .missing
    @State private var repair = false
    private enum LinkStatus { case missing, installed, moved, occupied, unavailable }
    private var manager: FileManager { .default }
    private var destination: URL {
        switch folder {
        case .agents: LocalPaths.home.appendingPathComponent(".agents/skills")
        case .claude: LocalPaths.home.appendingPathComponent(".claude/skills")
        case .custom: URL(fileURLWithPath: custom, isDirectory: true)
        }
    }
    private var resources: URL {
        if Bundle.main.bundleURL.pathExtension == "app", let resources = Bundle.main.resourceURL {
            return resources
        }
        return URL(fileURLWithPath: manager.currentDirectoryPath).appendingPathComponent("Resources")
    }
    private var library: SkillLibrary {
        SkillLibrary(
            source: resources.appendingPathComponent("Skills"), destination: destination, support: LocalPaths.support)
    }
    private var command: URL { resources.appendingPathComponent("daybreak") }
    private var link: URL { LocalPaths.home.appendingPathComponent(".local/bin/daybreak") }
    private var changes: [SkillCopy] { copies.filter(\.canSync) }
    private var displayPath: String {
        switch folder {
        case .agents: "~/.agents/skills"
        case .claude: "~/.claude/skills"
        case .custom: custom
        }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 15) {
                HStack {
                    Text("Agent skills").font(.title2.weight(.semibold))
                    Spacer()
                    if backupAvailable {
                        Button("Show Backups") { NSWorkspace.shared.open(library.backups) }
                    }
                    Tool("arrow.clockwise", "Check local skills again") { refresh() }
                }
                Text(
                    "Post local notifications or handle requests from a separate mailbox. Sync each folder you use, then ask your agent to use a skill by name."
                )
                .foregroundStyle(Color.dim).lineSpacing(2)
                HStack(spacing: 10) {
                    Picker(
                        "Install in",
                        selection: Binding(
                            get: { folder },
                            set: { value in
                                if value == .custom {
                                    choose()
                                } else {
                                    folder = value
                                    refresh()
                                }
                            })
                    ) {
                        ForEach(SkillFolder.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                    }.fixedSize()
                    Text(displayPath).font(.system(.callout, design: .monospaced)).lineLimit(1).truncationMode(.middle)
                        .foregroundStyle(Color.dim).help(destination.path)
                    Spacer(minLength: 0)
                    if folder == .custom { Button("Choose…") { choose() } }
                    if manager.fileExists(atPath: destination.path) {
                        Tool("folder", "Open skills folder") { NSWorkspace.shared.open(destination) }
                    }
                }
                VStack(spacing: 0) {
                    ForEach(copies) { copy in
                        skillRow(copy)
                        if copy.id != copies.last?.id { Divider().padding(.leading, 58) }
                    }
                }.overlay { RoundedRectangle(cornerRadius: 12).strokeBorder(Color.edge) }
                HStack {
                    Text(
                        changes.contains(where: \.overwrites)
                            ? "Resync saves a backup before replacing SKILL.md."
                            : "Only these four SKILL.md files are managed by Daybreak."
                    )
                    .font(.callout).foregroundStyle(Color.dim)
                    Spacer()
                    Button(changes.contains(where: \.overwrites) ? "Resync All…" : "Sync All") { request(changes) }
                        .buttonStyle(.borderedProminent).disabled(changes.isEmpty)
                }
                Divider().padding(.vertical, 3)
                cliSection
            }.frame(maxWidth: 680, alignment: .leading)
                .padding(.horizontal, 34).padding(.vertical, 24).frame(maxWidth: .infinity)
        }
        .onAppear {
            if folder == .custom && custom.isEmpty { folder = .agents }
            refresh()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            if pending.isEmpty { refresh() }
        }
        .alert(
            "Replace local skills?", isPresented: Binding(get: { !pending.isEmpty }, set: { if !$0 { pending = [] } }),
            presenting: pending
        ) { selection in
            Button("Back Up and Overwrite", role: .destructive) { sync(selection, overwrite: true) }
            Button("Cancel", role: .cancel) {}
        } message: { selection in
            let names = selection.filter(\.overwrites).map(\.id).joined(separator: "\n")
            Text(
                "Daybreak will back up and replace SKILL.md for these skills in \(displayPath).\n\n\(names)\n\nOther files stay unchanged. You can find the originals in Show Backups."
            )
        }
        .alert("Relink the Daybreak command?", isPresented: $repair) {
            Button("Relink") { installLink(replace: true) }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Update ~/.local/bin/daybreak to point to this copy of Daybreak.")
        }
    }

    private func skillRow(_ copy: SkillCopy) -> some View {
        HStack(spacing: 12) {
            Image(systemName: copy.skill.symbol).font(.system(size: 16, weight: .medium))
                .foregroundStyle(Color.sun).frame(width: 33, height: 33)
                .background(Color.sun.opacity(0.09), in: .rect(cornerRadius: 9))
            VStack(alignment: .leading, spacing: 4) {
                Text(copy.id).font(.system(size: 14, weight: .medium)).textSelection(.enabled)
                Text(copy.issue ?? copy.skill.summary).font(.callout).foregroundStyle(Color.dim)
                    .fixedSize(horizontal: false, vertical: true)
            }.frame(maxWidth: .infinity, alignment: .leading)
            HStack(spacing: 5) {
                if copy.status == .current {
                    Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                } else if copy.overwrites || copy.issue != nil {
                    Image(systemName: "exclamationmark.circle").foregroundStyle(Color.sun)
                }
                Text(copy.status.rawValue).foregroundStyle(Color.dim)
            }.font(.callout).fixedSize()
            Group {
                if copy.canSync {
                    Button(copy.overwrites ? "Resync…" : "Install") { request([copy]) }
                        .accessibilityLabel("\(copy.overwrites ? "Resync" : "Install") \(copy.id)")
                } else if copy.status == .current {
                    Button("Reveal") { NSWorkspace.shared.activateFileViewerSelecting([copy.target]) }
                        .accessibilityLabel("Reveal \(copy.id)")
                } else {
                    Text("—").foregroundStyle(Color.faint)
                }
            }.frame(width: 76, alignment: .trailing)
        }.padding(.horizontal, 14).padding(.vertical, 14)
    }

    private var cliSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Command line").font(.headline)
                Spacer()
                switch cli {
                case .installed: Label("Installed", systemImage: "checkmark.circle.fill").foregroundStyle(Color.dim)
                case .missing: Button("Install CLI") { installLink() }
                case .occupied: Text("Command path in use").foregroundStyle(Color.dim)
                case .moved: Button("Relink CLI…") { repair = true }
                case .unavailable: Text("Requires the packaged app").foregroundStyle(Color.dim)
                }
            }
            Text(
                cli == .occupied
                    ? "Daybreak won’t replace an unrelated file at ~/.local/bin/daybreak. Use the bundled command below."
                    : "Install a link at ~/.local/bin/daybreak. The skills also work directly from /Applications/Daybreak.app."
            )
            .foregroundStyle(Color.dim).font(.callout)
            HStack {
                Text("daybreak notify \"Task complete\" \"Ready for review\"")
                    .font(.system(.callout, design: .monospaced)).lineLimit(1).truncationMode(.middle)
                Spacer()
                Button("Copy Example") {
                    let path = (cli == .installed ? link : command).path.replacingOccurrences(of: "'", with: "'\\''")
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(
                        "'\(path)' notify 'Task complete' 'Ready for review'", forType: .string)
                    m.notify("Copied a command with the full path")
                }.disabled(cli == .unavailable)
            }.padding(12).background(Color.shell, in: .rect(cornerRadius: 9))
            if cli != .unavailable {
                Button("Send Test Notification") {
                    do {
                        try AgentNotice.parse([
                            "notify", "--agent", "Daybreak", "--thread", "setup",
                            "Your inbox is ready",
                            "This notification was delivered locally. Mark it Done when you’re finished.",
                        ]) { Data() }
                        .enqueue(in: LocalPaths.support)
                        m.importReports()
                    } catch { m.error = error.localizedDescription }
                }
            }
        }
    }

    private func choose() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = "Use Folder"
        panel.message = "Choose the folder that will contain the four skill directories."
        if panel.runModal() == .OK, let url = panel.url {
            custom = url.resolvingSymlinksInPath().path
            folder = .custom
            refresh()
        }
    }

    private func refresh() {
        copies = library.scan()
        backupAvailable = manager.fileExists(atPath: library.backups.path)
        cli = linkStatus()
    }

    private func request(_ selection: [SkillCopy]) {
        if selection.contains(where: \.overwrites) { pending = selection } else { sync(selection) }
    }

    private func sync(_ selection: [SkillCopy], overwrite: Bool = false) {
        do {
            let backup = try library.sync(selection, overwrite: overwrite)
            m.notify(
                backup != nil
                    ? "Skills synced · Originals backed up"
                    : selection.count == 1 ? "Skill installed" : "Skills installed")
        } catch { m.error = error.localizedDescription }
        refresh()
    }

    private func linkStatus() -> LinkStatus {
        guard manager.isExecutableFile(atPath: command.path) else { return .unavailable }
        if let dest = try? manager.destinationOfSymbolicLink(atPath: link.path) {
            if dest == command.path { return .installed }
            if dest.hasSuffix(".app/Contents/Resources/daybreak") { return .moved }
            return .occupied
        }
        return manager.fileExists(atPath: link.path) ? .occupied : .missing
    }

    private func installLink(replace: Bool = false) {
        do {
            let parent = link.deletingLastPathComponent()
            try manager.createDirectory(at: parent, withIntermediateDirectories: true)
            if replace, linkStatus() == .moved {
                let temp = parent.appendingPathComponent(".daybreak-\(UUID().uuidString)")
                try manager.createSymbolicLink(at: temp, withDestinationURL: command)
                defer { try? manager.removeItem(at: temp) }
                guard linkStatus() == .moved else { throw Problem("The link changed. Check the destination again.") }
                _ = try manager.replaceItemAt(link, withItemAt: temp)
            } else {
                try manager.createSymbolicLink(at: link, withDestinationURL: command)
            }
            m.notify("Installed ~/.local/bin/daybreak")
        } catch { m.error = error.localizedDescription }
        refresh()
    }
}
