import Combine
import DaybreakCore
import Network
import SwiftUI

struct DaybreakApp: App {
    @State private var model = Model()
    @Environment(\.openWindow) private var openWindow
    private var appearance: ColorScheme? {
        switch model.db.preferences.appearance {
        case "Dark": .dark
        case "Light": .light
        default: nil
        }
    }

    var body: some Scene {
        Window("Daybreak", id: "main") {
            RootView(model: model).environment(model.photos).environment(model)
                .preferredColorScheme(appearance)
                .onReceive(NotificationCenter.default.publisher(for: NSApplication.willTerminateNotification)) { _ in
                    model.stop()
                }
                .onReceive(NotificationCenter.default.publisher(for: NSApplication.willResignActiveNotification)) { _ in
                    model.save()
                }
        }
        .windowToolbarStyle(.unified)
        .defaultSize(width: 1150, height: 778)
        .windowResizability(.contentMinSize)
        .commands {
            CommandGroup(after: .appInfo) {
                if model.updates.configured {
                    Button("Check for Updates…") { model.updates.check() }.disabled(!model.updates.canCheck)
                }
            }
            CommandGroup(replacing: .newItem) {
                Button("New Message…") {
                    model.compose()
                    openWindow(id: "main")
                }.keyboardShortcut("n", modifiers: .command)
                Button("New Agent Conversation…") { model.newAgent = model.db.preferences.agent }.keyboardShortcut(
                    "n", modifiers: [.command, .shift])
                Button("Quick Lookup…") { model.toggleLookup() }.keyboardShortcut("k")
                Button("Search Conversations") { model.startSearch() }.keyboardShortcut("f")
                Button("Sync Now") { model.refresh(manual: true) }.keyboardShortcut("r")
            }
            CommandGroup(replacing: .sidebar) {
                Button("Toggle Avatar Sidebar") { model.toggleSidebar += 1 }.keyboardShortcut(
                    "s", modifiers: [.control, .command])
                SidebarPicker().pickerStyle(.menu)
                ConversationLayoutMenu()
                if ![.people, .requests].contains(model.route.page) {
                    Menu("Filter") { ConversationFilterMenu(m: model) }
                }
            }
            CommandMenu("Go") {
                Button("Back") { model.back() }.keyboardShortcut("[").disabled(model.backStack.isEmpty)
                Button("Forward") { model.forward() }.keyboardShortcut("]").disabled(model.forwardStack.isEmpty)
                Divider()
                Button("Inbox") { model.switchTab(.inbox) }.keyboardShortcut("1")
                Button("Stream") { model.switchTab(.stream) }.keyboardShortcut("2")
                Button("Archive") { model.switchTab(.archive) }.keyboardShortcut("3")
                Divider()
                Button("Follow-ups") { model.navigate(Route(page: .followUps)) }.keyboardShortcut("6")
                Button("Newsletters") { model.navigate(Route(page: .newsletters)) }.keyboardShortcut("7")
                Button("Updates") { model.navigate(Route(page: .updates)) }.keyboardShortcut("8")
                Button("Tracked Requests") { model.navigate(Route(page: .requests)) }
                Button("Drafts & Saved") { model.showMailboxPage(.workspace) }.keyboardShortcut("5")
                Button("Google Drive…") {
                    model.showDrive = true
                    openWindow(id: "main")
                }.keyboardShortcut("9")
                Button("Connections") { model.showSettings(.connections) }.keyboardShortcut("4")
                Divider()
                Button("Later") { model.navigate(Route(page: .later)) }
                Button("Following") { model.navigate(Route(page: .seeing)) }
                Button("Hidden") { model.navigate(Route(page: .hidden)) }
                Button("People") { model.navigate(Route(page: .people)) }
            }
            CommandGroup(replacing: .help) {
                Button("Keyboard Shortcuts") { model.showKeys = true }.keyboardShortcut("/")
            }
        }

        Settings {
            PreferencesView(m: model).environment(model.photos)
                .preferredColorScheme(appearance)
                .onDisappear { model.save() }
        }
    }
}

struct RootView: View {
    @Bindable var model: Model
    @Environment(\.openSettings) private var openSettings
    @AppStorage(SidebarMode.preference) private var sidebarMode: SidebarMode = .automatic
    @State private var narrow = false
    @State private var historyAccount: String?

    private var compact: Bool { sidebarMode == .icons || (sidebarMode == .automatic && narrow) }

    private var visibility: Binding<NavigationSplitViewVisibility> {
        Binding(
            get: { compact ? .detailOnly : .all },
            set: { value in
                if compact != (value == .detailOnly) { flipSidebar() }
            })
    }

    private func flipSidebar() {
        sidebarMode = compact ? .expanded : .icons
    }

    private var replySheet: Binding<MailDraft?> {
        Binding(
            get: { model.composing?.thread == nil ? nil : model.composing },
            set: { value in
                if model.newMessage == nil { model.composing = value }
            })
    }

    @ViewBuilder private var reader: some View {
        if let first = model.firstMessage {
            ScrollView {
                ChatBubble(
                    post: first.post, name: "You", agent: false,
                    mentions: Mention.sentHandles(in: first.post, people: model.db.people),
                    outgoingStatus: OutgoingStatus(m: model, outgoing: first)
                )
                .frame(maxWidth: 750).padding(26).frame(maxWidth: .infinity)
            }.defaultScrollAnchor(.bottom)
        } else if let draft = model.newMessage {
            ComposeView(m: model, draft: draft).id(draft.id)
        } else if let item = model.item {
            if item.usesTimeline {
                ConversationView(m: model, item: item).id(item.id)
            } else {
                ThreadView(m: model, item: item).id(item.id)
            }
        } else if model.route.page == .requests {
            TrackedRequestsView(m: model)
        } else if model.route.page == .people {
            PeopleView(m: model)
        } else {
            Listing(m: model)
        }
    }

    private var split: some View {
        NavigationSplitView(columnVisibility: visibility) {
            Sidebar(m: model)
                .frame(minWidth: 310, idealWidth: 337, maxWidth: 420)
                .navigationSplitViewColumnWidth(min: 310, ideal: 337, max: 420)
                .toolbar(removing: .sidebarToggle)
                .toolbar {
                    if !compact { ToolbarSpacer(.flexible, placement: .primaryAction) }
                    ToolbarItem(placement: .primaryAction) {
                        let name = compact ? "Expand Sidebar" : "Show Avatars Only"
                        Button(name, systemImage: "sidebar.left", action: flipSidebar)
                            .help(name + "  ⌃⌘S")
                    }
                    ToolbarItem(placement: .primaryAction) {
                        Button("New Message", systemImage: "square.and.pencil") { model.compose() }
                            .help("New message  ⌘N")
                    }
                }
        } detail: {
            HStack(spacing: 0) {
                if compact {
                    Sidebar(m: model, compact: true)
                        .frame(width: 86)
                        .background(SidebarMaterial().ignoresSafeArea())
                        .overlay(alignment: .trailing) { Divider().ignoresSafeArea() }
                }
                VStack(spacing: 0) {
                    if model.route.page == .inbox && model.newMessage == nil {
                        InboxNotices(m: model)
                    }
                    reader.frame(maxWidth: .infinity, maxHeight: .infinity)
                    if let pending = model.pendingSend, model.firstMessage == nil,
                        model.newMessage != nil || !pending.outgoing.belongs(to: model.item)
                    {
                        UndoSendBar(pending: pending) { model.undoSend(pending.id) }
                            .padding(.horizontal, 24).padding(.bottom, 18)
                    }
                    if model.route.page == .search,
                        let mailbox = model.db.mailbox(for: model.route.filters.mailAccount ?? historyAccount)
                            ?? model.db.mailboxes.first
                    {
                        MailHistoryBar(m: model, mailbox: mailbox, selection: $historyAccount).id(mailbox.id)
                    }
                }.background(Color.paper)
            }
            .navigationTitle("")
            .toolbar {
                ToolbarItem(placement: .navigation) {
                    ReaderTitle(m: model)
                }.sharedBackgroundVisibility(.hidden)
            }
        }
        .frame(minWidth: 880, minHeight: 560)
        .onGeometryChange(for: Bool.self) {
            $0.size.width < 1000
        } action: {
            narrow = $0
        }
        .onChange(of: model.toggleSidebar) { flipSidebar() }
        .onChange(of: model.focusSearch) { if compact { sidebarMode = .expanded } }
        .task(id: model.searchRequest) { await model.runSearch() }
        .onChange(of: model.route.query) { model.searchLimit = 100 }
        .onChange(of: model.route.filters) { model.selection = nil }
        .onChange(of: model.inboxScope) { model.selection = nil }
        .disabled(model.quickLookup != nil)
        .accessibilityHidden(model.quickLookup != nil)
        .overlay {
            if let lookup = model.quickLookup {
                LookupPanel(m: model, compact: compact, lookup: lookup)
            }
        }
    }

    var body: some View {
        split
            .onChange(of: model.db.mcpAccounts, initial: true) { model.configureMCP() }
            .onChange(of: model.settingsRequest) { openSettings() }
            .onChange(of: model.db.preferences.showSample) { _, visible in
                if !visible { model.clearSampleNavigation() }
            }
            .overlay(alignment: .bottom) {
                if model.pendingSend == nil, let message = model.message {
                    HStack(spacing: 16) {
                        Text(message).lineLimit(1)
                        if model.reversal != nil {
                            Button("Undo") { model.undo() }.fontWeight(.semibold).buttonStyle(.plain)
                        }
                        Button {
                            model.message = nil
                        } label: {
                            Image(systemName: "xmark").font(.caption)
                        }.buttonStyle(.plain)
                    }.padding(.horizontal, 16).padding(.vertical, 11).glassEffect(.regular, in: .capsule).padding(
                        .bottom, 44)
                }
            }
            .sheet(item: replySheet) { draft in ComposeView(m: model, draft: draft) }
            .sheet(item: $model.newAgent) { source in NewChat(m: model, agent: source) }
            .sheet(isPresented: $model.showDrive) { DriveBrowser(m: model) }
            .sheet(isPresented: $model.showKeys) { KeysView() }
            .alert("Daybreak", isPresented: Binding(get: { model.error != nil }, set: { if !$0 { model.error = nil } }))
        {
            Button("OK") { model.error = nil }
        } message: {
            Text(model.error ?? "")
        }
            .onAppear {
                if model.route == Route() && model.db.mailboxes.isEmpty { model.route.scope = .priority }
                if model.route.page == .inbox && model.route.thread == nil && model.newMessage == nil,
                    let row = model.rows.first(where: { !$0.unread || $0.sample })
                {
                    model.open(row.id)
                }
                NSApp.setActivationPolicy(.regular)
                NSApp.activate(ignoringOtherApps: true)
            }
            .background { InboxKeyMonitor(handle: handle) }
            .onDisappear { model.stop() }
            .onChange(of: model.db.unreadNotifications, initial: true) { _, count in
                NSApp.dockTile.badgeLabel = count == 0 ? nil : String(count)
            }
            .onReceive(
                DistributedNotificationCenter.default().publisher(for: AgentNotice.wake).receive(on: RunLoop.main)
            ) {
                _ in
                model.importReports()
            }
            .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didWakeNotification)) { _ in
                model.wake()
            }
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
                model.importReports()
                model.photos.updateLocalAccess(enabled: model.useMacPhotos)
            }
            .task(id: model.nextImport) { await model.continueImport() }
            .task(id: model.shouldReviewMail) { await model.prepareMail() }
            .task(id: model.outreachScan) { await model.reviewOutreach() }
            .task {
                model.updates.start()
                await model.restoreGmail()
                let network = NWPathMonitor()
                network.pathUpdateHandler = { path in
                    guard path.status == .satisfied else { return }
                    Task { @MainActor in
                        if model.retries.values.contains(where: \.offline) { model.wake() }
                    }
                }
                network.start(queue: .main)
                defer { network.cancel() }
                while !Task.isCancelled {
                    model.tick()
                    model.refresh(manual: false)
                    do { try await Task.sleep(for: .seconds(30)) } catch { return }
                }
            }
    }

    private func handle(_ event: NSEvent) -> Bool {
        guard model.quickLookup == nil, model.newMessage == nil, event.window == NSApp.mainWindow,
            NSApp.mainWindow?.attachedSheet == nil,
            event.modifierFlags.intersection([.command, .control, .option]).isEmpty
        else { return false }
        if let pending = model.pendingSend, event.charactersIgnoringModifiers?.lowercased() == "z",
            !(NSApp.keyWindow?.firstResponder is NSText)
        {
            model.undoSend(pending.id)
            return true
        }
        if model.firstMessage != nil {
            if event.keyCode == 53 {
                model.leaveNewMessage()
                return true
            }
            return false
        }
        guard model.route.page != .people else { return false }
        if NSApp.keyWindow?.firstResponder is NSText {
            if model.route.page == .search && model.item == nil, [36, 76].contains(event.keyCode),
                let first = model.active, (event.window?.firstResponder as? NSTextView)?.hasMarkedText() != true
            {
                event.window?.makeFirstResponder(nil)
                model.open(first.id)
                return true
            }
            if event.keyCode == 53 {
                NSApp.keyWindow?.makeFirstResponder(nil)
                return true
            }
            return false
        }
        if event.keyCode == 53 {
            if model.route.thread == nil && model.route.filters != .init() {
                model.route.filters = .init()
            } else if model.route.thread != nil || model.route.page != .inbox {
                model.back()
            }
            return true
        }
        if model.route.page == .requests && model.item == nil { return false }
        if model.route.page == .search && model.item == nil && ![125, 126, 36].contains(event.keyCode) { return false }
        if event.charactersIgnoringModifiers?.lowercased() == "z", model.reversal != nil {
            model.undo()
            return true
        }
        if event.characters == "?" {
            model.showKeys = true
            return true
        }
        guard let item = model.active else { return false }
        switch event.keyCode {
        case 125: model.step(1)
        case 126: model.step(-1)
        case 36 where model.item == nil: model.open(item.id)
        default:
            let key = event.charactersIgnoringModifiers?.lowercased()
            if let key, ["e", "l", "s"].contains(key), model.item == nil, model.selection != item.id { return false }
            switch key {
            case "j": model.step(1)
            case "k": model.step(-1)
            case "r", "t":
                model.focusComposer(for: item, team: key == "t")
            case "e": model.move(item, to: item.bucket == .closed ? .needs : .closed)
            case "l": model.move(item, to: .later, until: model.tomorrow())
            case "s": model.edit(item.id) { $0.saved.toggle() }
            default: return false
            }
        }
        return true
    }
}

/// A separate Settings window can be key while the inbox remains onscreen.
/// Single-key inbox actions belong exclusively to the window hosting this view.
struct InboxKeyMonitor: NSViewRepresentable {
    let handle: (NSEvent) -> Bool

    final class Coordinator {
        var monitor: Any?
        var handle: ((NSEvent) -> Bool)?
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        let coordinator = context.coordinator
        coordinator.monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) {
            [weak view, weak coordinator] event in
            guard let window = view?.window, event.window === window else { return event }
            return coordinator?.handle?(event) == true ? nil : event
        }
        return view
    }

    func updateNSView(_ view: NSView, context: Context) { context.coordinator.handle = handle }

    static func dismantleNSView(_ view: NSView, coordinator: Coordinator) {
        if let monitor = coordinator.monitor { NSEvent.removeMonitor(monitor) }
    }
}

extension Color {
    static func paired(_ light: Int, _ dark: Int) -> Color {
        Color(
            nsColor: NSColor(name: nil) { appearance in
                let code = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light
                return NSColor(
                    srgbRed: CGFloat(code >> 16) / 255, green: CGFloat((code >> 8) & 255) / 255,
                    blue: CGFloat(code & 255) / 255, alpha: 1)
            })
    }
    static let shell = Color(nsColor: .windowBackgroundColor)
    static let paper = Color(nsColor: .textBackgroundColor)
    static let ink = Color(nsColor: .labelColor)
    static let dim = Color(nsColor: .secondaryLabelColor)
    static let faint = Color(nsColor: .secondaryLabelColor)
    static let rule = Color(nsColor: .separatorColor).opacity(0.6)
    static let edge = Color(nsColor: .separatorColor)
    static let sun = Color(nsColor: .systemOrange)
    static let highlight = Color(nsColor: .unemphasizedSelectedContentBackgroundColor)
}

struct Hover: ButtonStyle {
    var active = false
    @State private var over = false
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.contentShape(Rectangle())
            .background(
                configuration.isPressed
                    ? Color.ink.opacity(0.12)
                    : active ? Color.highlight : over ? Color.ink.opacity(0.045) : Color.clear,
                in: .rect(cornerRadius: 8)
            )
            .onHover { over = $0 }
    }
}

struct Tool: View {
    let symbol: String
    let help: String
    var action: () -> Void
    init(_ symbol: String, _ help: String, action: @escaping () -> Void) {
        self.symbol = symbol
        self.help = help
        self.action = action
    }
    var body: some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 14, weight: .medium)).foregroundStyle(Color.dim).frame(
                width: 30, height: 30)
        }
        .buttonStyle(Hover()).help(help).accessibilityLabel(help)
    }
}

struct Key: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View {
        Text(text).font(.system(size: 11, weight: .medium)).foregroundStyle(Color.faint)
            .padding(.horizontal, 5).frame(minWidth: 19, minHeight: 18).background(
                Color.paper.opacity(0.6), in: .rect(cornerRadius: 4)
            )
            .overlay { RoundedRectangle(cornerRadius: 4).strokeBorder(Color.edge, lineWidth: 0.7) }
    }
}

struct Mark: View {
    let source: Source
    var size: CGFloat = 16
    private static let images: [Source: NSImage] = Dictionary(
        uniqueKeysWithValues: Source.allCases.compactMap { source -> (Source, NSImage)? in
            let name = source == .codex ? "openai" : source.rawValue.lowercased()
            let path =
                Bundle.main.url(forResource: name, withExtension: "svg", subdirectory: "Marks")
                ?? URL(fileURLWithPath: FileManager.default.currentDirectoryPath).appendingPathComponent(
                    "Resources/Marks/\(name).svg")
            guard let image = NSImage(contentsOf: path) else { return nil }
            return (source, image)
        })
    var body: some View {
        Group {
            if source == .drive {
                Image(systemName: "externaldrive.fill").resizable().scaledToFit().foregroundStyle(.blue)
            } else if let image = Self.images[source] {
                Image(nsImage: image).renderingMode([.gmail, .slack].contains(source) ? .original : .template)
                    .resizable().scaledToFit()
                    .foregroundStyle(
                        source == .claude
                            ? Color(red: 0.83, green: 0.44, blue: 0.32)
                            : source == .linear ? Color.paired(0x5e64ca, 0x989cfb) : Color.ink)
            } else {
                Image(systemName: source.agent ? "sparkles" : "tray")
            }
        }.frame(width: size, height: size).accessibilityLabel(source.rawValue)
    }
}
