import Combine
import DaybreakCore
import SwiftUI

struct DaybreakApp: App {
    @State private var model = Model()
    var body: some Scene {
        Window("Daybreak", id: "main") {
            RootView(model: model)
                .preferredColorScheme(
                    model.db.preferences.appearance == "Dark"
                        ? .dark : model.db.preferences.appearance == "Light" ? .light : nil
                )
                .onReceive(NotificationCenter.default.publisher(for: NSApplication.willTerminateNotification)) { _ in
                    model.stop()
                }
                .onReceive(NotificationCenter.default.publisher(for: NSApplication.willResignActiveNotification)) { _ in
                    model.save()
                }
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 1150, height: 720)
        .windowResizability(.contentMinSize)
        .commands {
            CommandGroup(after: .appInfo) {
                if model.updates.configured {
                    Button("Check for Updates…") { model.updates.check() }.disabled(!model.updates.canCheck)
                }
            }
            CommandGroup(replacing: .appSettings) {
                Button("Settings…") { model.navigate(Route(page: .settings)) }.keyboardShortcut(",")
            }
            CommandGroup(replacing: .newItem) {
                Button("New Message…") { model.compose() }.keyboardShortcut("n")
                Button("New Chat…") { model.showNew = true }.keyboardShortcut("n", modifiers: [.command, .shift])
                Button("Search") { model.startSearch() }.keyboardShortcut("k")
                Button("Sync Now") { model.refresh(manual: true) }.keyboardShortcut("r")
            }
            CommandMenu("Go") {
                Button("Back") { model.back() }.keyboardShortcut("[").disabled(model.backStack.isEmpty)
                Button("Forward") { model.forward() }.keyboardShortcut("]").disabled(model.forwardStack.isEmpty)
                Divider()
                Button("Inbox") { model.navigate(Route()) }.keyboardShortcut("1")
                Button("Drafts & Saved") { model.navigate(Route(page: .workspace)) }.keyboardShortcut("2")
                Button("Chats") { model.navigate(Route(page: .chats)) }.keyboardShortcut("3")
                Button("Notifications") { model.navigate(Route(page: .notifications)) }.keyboardShortcut("5")
                Button("Connections") { model.navigate(Route(page: .connections)) }.keyboardShortcut("4")
            }
            CommandGroup(replacing: .help) {
                Button("Keyboard Shortcuts") { model.showKeys = true }.keyboardShortcut("/")
            }
        }
    }
}

struct RootView: View {
    @Bindable var model: Model
    @State private var monitor: Any?
    var body: some View {
        HStack(spacing: 0) {
            Sidebar(m: model).frame(width: 214)
            Group {
                if let item = model.item {
                    ThreadView(m: model, item: item).id(item.id)
                } else if model.route.page == .waiting || model.route.page == .decisions {
                    RequestBoard(m: model)
                } else if model.route.page == .people {
                    PeopleView(m: model)
                } else if model.route.page == .connections {
                    Connections(m: model)
                } else if model.route.page == .settings {
                    PreferencesView(m: model)
                } else {
                    Listing(m: model)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color.paper)
            .clipShape(.rect(cornerRadius: 15))
            .overlay { RoundedRectangle(cornerRadius: 15).strokeBorder(Color.rule) }
            .padding([.vertical, .trailing], 9)
        }
        .frame(minWidth: 960, minHeight: 610)
        .background(Color.shell)
        .foregroundStyle(Color.ink)
        .tint(Color.sun)
        .ignoresSafeArea()
        .overlay(alignment: .bottom) {
            if let message = model.message {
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
                }.padding(.horizontal, 16).padding(.vertical, 11).background(Color.ink, in: .capsule)
                    .foregroundStyle(Color.paper).shadow(color: .black.opacity(0.12), radius: 12, y: 4).padding(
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
            guard monitor == nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
                handle(event) ? nil : event
            }
        }
        .onDisappear {
            if let monitor {
                NSEvent.removeMonitor(monitor)
                self.monitor = nil
            }
            model.stop()
        }
        .onChange(of: model.db.unreadNotifications, initial: true) { _, count in
            NSApp.dockTile.badgeLabel = count == 0 ? nil : String(count)
        }
        .onReceive(DistributedNotificationCenter.default().publisher(for: AgentNotice.wake).receive(on: RunLoop.main)) {
            _ in
            model.importReports()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            model.importReports()
        }
        .task {
            model.updates.start()
            while !Task.isCancelled {
                model.tick()
                model.refresh(manual: false)
                do { try await Task.sleep(for: .seconds(30)) } catch { return }
            }
        }
    }

    private func handle(_ event: NSEvent) -> Bool {
        guard event.window == NSApp.mainWindow, NSApp.mainWindow?.attachedSheet == nil,
            event.modifierFlags.intersection([.command, .control, .option]).isEmpty,
            model.route.page != .settings, model.route.page != .connections, model.route.page != .people
        else { return false }
        if NSApp.keyWindow?.firstResponder is NSText {
            if event.keyCode == 53 {
                NSApp.keyWindow?.makeFirstResponder(nil)
                return true
            }
            return false
        }
        if event.keyCode == 53 {
            if model.route.thread != nil || model.route.page != .inbox { model.back() }
            return true
        }
        if [.waiting, .decisions].contains(model.route.page) && model.item == nil { return false }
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
            switch event.charactersIgnoringModifiers?.lowercased() {
            case "j": model.step(1)
            case "k": model.step(-1)
            case "r":
                if model.item == nil { model.open(item.id) }
                Task { @MainActor in
                    await Task.yield()
                    model.focusCompose += 1
                }
            case "e": model.move(item, to: item.bucket == .closed ? .needs : .closed)
            case "l": model.move(item, to: .later, until: model.tomorrow())
            case "s": model.edit(item.id) { $0.saved.toggle() }
            default: return false
            }
        }
        return true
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
    static let shell = paired(0xf7f7f9, 0x202125)
    static let paper = paired(0xffffff, 0x191a1e)
    static let ink = paired(0x1b1d28, 0xf1f2f6)
    static let dim = paired(0x53586a, 0xbcbecb)
    static let faint = paired(0x757b8c, 0x999faf)
    static let rule = paired(0xececf0, 0x313237)
    static let edge = paired(0xdddfe5, 0x404147)
    static let sun = paired(0xed621f, 0xff8841)
    static let highlight = paired(0xeaeaec, 0x34353b)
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

struct Sidebar: View {
    @Bindable var m: Model
    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack {
                Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 28, height: 28)
                Text("Daybreak").font(.system(size: 16, weight: .semibold)).tracking(-0.3)
                Spacer()
                Tool("square.and.pencil", "New message  ⌘N") { m.compose() }
            }.padding(.leading, 4).padding(.bottom, 12)
            Button {
                m.startSearch()
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass")
                    Text("Search")
                    Spacer()
                    Text("⌘K").font(.system(size: 11, weight: .medium))
                }.foregroundStyle(Color.faint).padding(.horizontal, 10).frame(height: 32)
                    .overlay { RoundedRectangle(cornerRadius: 8).strokeBorder(Color.edge) }
            }.buttonStyle(Hover(active: m.route.page == .search)).padding(.bottom, 10)
            ScrollView(.vertical, showsIndicators: false) {
                VStack(alignment: .leading, spacing: 3) {
                    nav(.inbox, "tray", count: m.count(.needs))
                    nav(.waiting, "clock.arrow.circlepath", count: m.openRequests)
                    nav(.seeing, "eye", count: m.count(.seeing))
                    nav(.decisions, "checkmark.seal")
                    nav(.later, "clock", count: m.count(.later))
                    nav(.archive, "archivebox")
                    Text("Workspace").font(.system(size: 12, weight: .medium)).foregroundStyle(Color.faint).padding(
                        .leading, 10
                    ).padding(.top, 14).padding(.bottom, 4)
                    nav(.notifications, "bell", count: m.db.unreadNotifications)
                    nav(.workspace, "doc.text", label: "Drafts & saved")
                    nav(.chats, "bubble.left.and.bubble.right")
                }
            }
            Spacer()
            nav(.people, "person.2")
            nav(.connections, "square.grid.2x2", count: m.issues.count)
            nav(.settings, "gearshape")
            Divider().opacity(0.6).padding(.vertical, 9)
            Button {
                m.navigate(Route(page: .connections))
            } label: {
                HStack(spacing: 10) {
                    Image(systemName: m.db.preferences.showSample ? "sunrise.fill" : "person.crop.circle.fill")
                        .font(.system(size: 15)).foregroundStyle(Color.sun)
                        .frame(width: 30, height: 30).background(Color.sun.opacity(0.1), in: .circle)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(m.db.preferences.showSample ? "Sample inbox" : "My inbox").font(
                            .system(size: 13, weight: .medium))
                        Text(m.db.accounts.isEmpty ? "Connect apps" : "\(m.db.accounts.count) connected").font(
                            .system(size: 11.5)
                        ).foregroundStyle(Color.faint)
                    }
                    Spacer()
                    Image(systemName: "chevron.right").font(.caption).foregroundStyle(Color.faint)
                }.padding(7)
            }.buttonStyle(Hover())
        }.padding(.horizontal, 13).padding(.top, 46).padding(.bottom, 12)
    }
    func nav(_ page: Page, _ icon: String, label: String? = nil, count: Int = 0) -> some View {
        Button {
            m.navigate(Route(page: page))
        } label: {
            HStack(spacing: 9) {
                Image(systemName: icon).frame(width: 18).font(.system(size: 14)).foregroundStyle(Color.dim)
                Text(label ?? page.rawValue).font(
                    .system(size: 13.5, weight: m.route.page == page ? .medium : .regular))
                Spacer()
                if count > 0 {
                    Text("\(count)").foregroundStyle(
                        page == .notifications ? Color.white : page == .connections ? Color.sun : Color.faint
                    ).font(
                        .system(size: 12)
                    ).monospacedDigit()
                        .padding(.horizontal, page == .notifications ? 6 : 0).frame(minHeight: 18)
                        .background(
                            page == .notifications ? Color(red: 0.76, green: 0.27, blue: 0.05) : .clear, in: Capsule()
                        )
                        .accessibilityLabel(page == .notifications ? "\(count) unread" : "\(count)")
                }
            }.padding(.horizontal, 10).frame(height: 34)
        }.buttonStyle(Hover(active: m.route.page == page))
    }
}

struct Header<Actions: View>: View {
    var m: Model
    @ViewBuilder var actions: () -> Actions
    var body: some View {
        HStack(spacing: 4) {
            Tool("chevron.left", "Back  ⌘[") { m.back() }.disabled(m.backStack.isEmpty).opacity(
                m.backStack.isEmpty ? 0.36 : 1)
            Tool("chevron.right", "Forward  ⌘]") { m.forward() }.disabled(m.forwardStack.isEmpty).opacity(
                m.forwardStack.isEmpty ? 0.36 : 1)
            Text(m.route.page.rawValue).font(.system(size: 18, weight: .medium)).tracking(-0.35).padding(.leading, 8)
            Spacer()
            actions()
        }.frame(height: 61).padding(.horizontal, 17)
    }
}
