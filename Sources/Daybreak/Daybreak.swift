import Combine
import DaybreakCore
import Network
import SwiftUI

struct DaybreakApp: App {
    @State private var model = Model()
    private var appearance: ColorScheme? {
        switch model.db.preferences.appearance {
        case "Dark": .dark
        case "Light": .light
        default: nil
        }
    }

    var body: some Scene {
        Window("Daybreak", id: "main") {
            RootView(model: model).environment(model.photos)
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
                Button("New Message…") { model.compose() }.keyboardShortcut("n")
                Button("New Agent Conversation…") { model.showNew = true }.keyboardShortcut(
                    "n", modifiers: [.command, .shift])
                Button("Search") { model.startSearch() }.keyboardShortcut("k")
                Button("Sync Now") { model.refresh(manual: true) }.keyboardShortcut("r")
            }
            CommandGroup(after: .sidebar) {
                SidebarPicker().pickerStyle(.menu)
                if model.route.thread == nil && ![.people, .followUps].contains(model.route.page) {
                    Menu("Filter") { ConversationFilterMenu(m: model) }
                }
            }
            CommandMenu("Go") {
                Button("Back") { model.back() }.keyboardShortcut("[").disabled(model.backStack.isEmpty)
                Button("Forward") { model.forward() }.keyboardShortcut("]").disabled(model.forwardStack.isEmpty)
                Divider()
                Button("Inbox") { model.navigate(Route()) }.keyboardShortcut("1")
                Button("Follow-ups") { model.navigate(Route(page: .followUps)) }.keyboardShortcut("6")
                Button("Drafts & Saved") { model.navigate(Route(page: .workspace)) }.keyboardShortcut("2")
                Button("Connections") { model.showSettings(.connections) }.keyboardShortcut("4")
                Divider()
                Button("Archive") { model.navigate(Route(page: .archive)) }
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
    @State private var columns: NavigationSplitViewVisibility = .all
    @FocusState private var searching: Bool
    @FocusState private var sidebarFocused: Bool
    @FocusState private var railSearch: Bool
    @AppStorage(SidebarMode.preference) private var sidebarMode: SidebarMode = .automatic
    @State private var narrow = false

    private var compact: Bool { sidebarMode == .icons || (sidebarMode == .automatic && narrow) }

    private var visibility: Binding<NavigationSplitViewVisibility> {
        Binding(
            get: { columns },
            set: { value in
                if compact && value == .all { sidebarMode = narrow ? .expanded : .automatic }
                columns = value
            })
    }

    @ViewBuilder private var compactQuery: some View {
        if compact && model.route.page == .search && model.item == nil {
            HStack {
                SidebarIcon.search.image.foregroundStyle(.secondary)
                TextField("Search", text: query).textFieldStyle(.plain)
                    .focused($railSearch)
                    .task(id: model.focusSearch) {
                        // Let the outgoing sidebar selection relinquish focus first.
                        await Task.yield()
                        if !Task.isCancelled { railSearch = true }
                    }
                Button("Close search", systemImage: "xmark.circle.fill") { model.back() }
                    .labelStyle(.iconOnly).buttonStyle(.plain).foregroundStyle(.secondary)
            }.padding(.horizontal, 10).frame(height: 30).background(.quaternary, in: .capsule)
                .padding(.horizontal, 18).padding(.vertical, 8)
        }
    }

    private var query: Binding<String> {
        Binding(
            get: { model.route.page == .search ? model.route.query : "" },
            set: { value in
                // AppKit commits the search text again when the field resigns first responder.
                // A repeated value must not reopen the results over the selected conversation.
                guard value != model.route.query else { return }
                if model.route.page == .search && model.item == nil {
                    model.route.query = value
                    model.selection = nil
                } else if !value.isEmpty || model.route.page == .search {
                    model.navigate(Route(page: .search, query: value))
                }
            })
    }

    var body: some View {
        NavigationSplitView(columnVisibility: visibility) {
            Sidebar(m: model)
                .focused($sidebarFocused)
                .searchable(text: query, placement: .sidebar, prompt: "Search")
                .searchFocused($searching)
                .frame(minWidth: 200, idealWidth: 218, maxWidth: 300)
                .navigationSplitViewColumnWidth(min: 200, ideal: 218, max: 300)
        } detail: {
            HStack(spacing: 0) {
                if compact {
                    Sidebar(m: model, compact: true)
                        .focused($sidebarFocused)
                        .frame(width: 58)
                        .background(Color.shell)
                    Divider()
                }
                VStack(spacing: 0) {
                    compactQuery
                    Group {
                        if let item = model.item {
                            if item.usesTimeline {
                                ConversationView(m: model, item: item).id(item.id)
                            } else {
                                ThreadView(m: model, item: item).id(item.id)
                            }
                        } else if model.route.page == .followUps {
                            FollowUpsView(m: model)
                        } else if model.route.page == .people {
                            PeopleView(m: model)
                        } else {
                            Listing(m: model)
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    if let pending = model.pendingSend {
                        UndoSendBar(pending: pending) { model.undoSend(pending.id) }
                            .padding(.horizontal, 24).padding(.bottom, 18)
                    }
                }.background(Color.paper)
            }
            .navigationTitle(model.item?.title ?? model.route.page.rawValue)
            .navigationSubtitle(subtitle)
            .toolbar {
                ToolbarItemGroup(placement: .navigation) {
                    Button("Back", systemImage: "chevron.left") { model.back() }
                        .disabled(model.backStack.isEmpty && model.item == nil).help("Back  ⌘[")
                    if model.item == nil {
                        Button("Forward", systemImage: "chevron.right") { model.forward() }
                            .disabled(model.forwardStack.isEmpty).help("Forward  ⌘]")
                    }
                }
                if ![.people, .followUps].contains(model.route.page) || model.item != nil {
                    ToolbarItem(placement: .primaryAction) {
                        Button("New message", systemImage: "square.and.pencil") { model.compose() }
                            .help("New message  ⌘N")
                    }
                }
            }
        }
        .frame(minWidth: 760, minHeight: 560)
        .onGeometryChange(for: Bool.self) {
            $0.size.width < 1000
        } action: {
            narrow = $0
        }
        .onChange(of: compact, initial: true) { _, iconsOnly in
            // The rail shares the detail column so it can be narrower than the titlebar controls.
            columns = iconsOnly ? .detailOnly : .all
        }
        .onChange(of: sidebarMode) {
            if !compact { columns = .all }
        }
        .onChange(of: model.settingsRequest) { openSettings() }
        .onChange(of: model.db.preferences.showSample) { _, visible in
            if !visible { model.clearSampleNavigation() }
        }
        .onChange(of: model.focusSearch) {
            if !compact {
                columns = .all
                searching = true
            }
        }
        .onChange(of: model.route.thread) { _, id in if id != nil { searching = false } }
        .onChange(of: model.route.page) { _, page in if page != .search { searching = false } }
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
        .sheet(item: $model.composing) { draft in ComposeView(m: model, draft: draft) }
        .sheet(isPresented: $model.showNew) { NewChat(m: model) }
        .sheet(isPresented: $model.showKeys) { KeysView() }
        .alert("Daybreak", isPresented: Binding(get: { model.error != nil }, set: { if !$0 { model.error = nil } })) {
            Button("OK") { model.error = nil }
        } message: {
            Text(model.error ?? "")
        }
        .onAppear {
            NSApp.setActivationPolicy(.regular)
            NSApp.activate(ignoringOtherApps: true)
        }
        .background { InboxKeyMonitor(handle: handle) }
        .onDisappear { model.stop() }
        .onChange(of: model.db.unreadNotifications, initial: true) { _, count in
            NSApp.dockTile.badgeLabel = count == 0 ? nil : String(count)
        }
        .onReceive(DistributedNotificationCenter.default().publisher(for: AgentNotice.wake).receive(on: RunLoop.main)) {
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
        .task(id: model.canCleanUpMail) {
            guard model.canCleanUpMail else { return }
            let changes = await model.db.mailCleanup(contacts: Set(model.photos.contacts.map(\.email)))
            guard !Task.isCancelled, !changes.isEmpty else { return }
            model.db.applyMailCleanup(changes, contacts: Set(model.photos.contacts.map(\.email)))
        }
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

    private var subtitle: String {
        guard let item = model.item else {
            let labels = model.route.filters.labels
            return labels.count > 2 ? "\(labels.count) filters" : labels.joined(separator: " · ")
        }
        let mailbox =
            item.usesTimeline
            ? (Conversation(item: item, linked: [], team: model.db.team).internalOnly && !item.context.isEmpty
                ? item.context : item.mailAccount ?? item.context)
            : item.source.rawValue
        return [mailbox, item.sample ? "Sample" : ""].filter { !$0.isEmpty }.joined(separator: " · ")
    }

    private func handle(_ event: NSEvent) -> Bool {
        guard event.window == NSApp.mainWindow, NSApp.mainWindow?.attachedSheet == nil,
            event.modifierFlags.intersection([.command, .control, .option]).isEmpty
        else { return false }
        if let pending = model.pendingSend, event.charactersIgnoringModifiers?.lowercased() == "z",
            !(NSApp.keyWindow?.firstResponder is NSText)
        {
            model.undoSend(pending.id)
            return true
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
        // While the sidebar owns focus, let its native list navigate between mailboxes.
        if sidebarFocused && model.item == nil && model.selection == nil && [125, 126].contains(event.keyCode) {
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
        if model.route.page == .followUps && model.item == nil { return false }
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
private struct InboxKeyMonitor: NSViewRepresentable {
    let handle: (NSEvent) -> Bool

    final class Coordinator {
        var monitor: Any?
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        context.coordinator.monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak view] event in
            guard let window = view?.window, event.window === window else { return event }
            return handle(event) ? nil : event
        }
        return view
    }

    func updateNSView(_ view: NSView, context: Context) {}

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
            if let image = Self.images[source] {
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

struct Priority: View {
    let item: Item
    var body: some View {
        HStack(alignment: .bottom, spacing: 1.6) {
            ForEach(1...4, id: \.self) { n in
                RoundedRectangle(cornerRadius: 1.2).fill(
                    n <= item.priority ? (item.priority == 4 ? Color.sun : Color.dim) : Color.edge
                )
                .frame(width: 2.6, height: CGFloat(n) * 3.2)
            }
        }.help(item.reason).accessibilityLabel("Priority \(item.priority) of 4. \(item.reason)")
    }
}
