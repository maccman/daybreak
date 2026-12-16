import DaybreakCore
import SwiftUI

enum SidebarMode: String, CaseIterable {
    case automatic = "Automatic"
    case expanded = "Icons and Text"
    case icons = "Icons Only"

    static let preference = "sidebarMode"
}

struct SidebarPicker: View {
    @AppStorage(SidebarMode.preference) private var mode: SidebarMode = .automatic

    var body: some View {
        Picker("Sidebar", selection: $mode) {
            ForEach(SidebarMode.allCases, id: \.self) { Text($0.rawValue) }
        }.help("Automatic uses icons only in narrow windows")
    }
}

struct Sidebar: View {
    let m: Model
    var compact = false
    @Environment(\.sidebarRowSize) private var size

    private var selection: Binding<Page?> {
        Binding(
            get: { m.route.page },
            set: { page in
                guard let page else { return }
                m.navigate(Route(page: page))
            })
    }

    var body: some View {
        let overview = m.overview
        List(selection: selection) {
            row(
                .inbox, .inbox,
                count: !m.db.mailboxes.isEmpty && !m.db.preferences.preferAll
                    ? overview.priorityUnread : overview.unread)
            row(.followUps, .followUps, count: overview.awaitingMe)
            row(.newsletters, .newsletters, count: overview.newslettersUnread)
            row(.updates, .updates, count: overview.updatesUnread)
            row(.people, .people)
            row(.workspace, .bookmark)
            row(.later, .later)
            row(.archive, .archive)
        }
        .listStyle(.sidebar)
        .scrollContentBackground(compact ? .hidden : .automatic)
        .safeAreaInset(edge: .top, spacing: 0) {
            if compact {
                Button {
                    m.startSearch()
                } label: {
                    SidebarIcon.search.image.frame(width: 36, height: 32)
                }
                .buttonStyle(Hover(active: m.route.page == .search))
                .help("Search  ⌘K").accessibilityLabel("Search")
                .padding(.top, 10).padding(.bottom, -8)
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            VStack(spacing: 4) {
                MailActivity(m: m, compact: compact)
                footer
            }
            .padding(.horizontal, compact ? 0 : 10).padding(.bottom, 10)
        }
    }

    private func row(_ page: Page, _ glyph: SidebarIcon, count: Int = 0) -> some View {
        let selected = m.route.page == page
        let detail = page == .followUps ? "\(count) awaiting you" : "\(count) unread"
        let title = count > 0 ? "\(page.rawValue), \(detail)" : page.rawValue
        return HStack(spacing: 9) {
            glyph.image
                .foregroundStyle(.primary).opacity(selected ? 1 : 0.78)
                .overlay(alignment: .topTrailing) {
                    if compact && count > 0 {
                        Circle().fill(selected ? Color.primary : .accentColor)
                            .frame(width: 5, height: 5).offset(x: 5, y: -2)
                    }
                }
            if !compact {
                Text(page.rawValue).lineLimit(1)
                Spacer(minLength: 0)
                if count > 0 {
                    Text(count, format: .number)
                        .font(.system(.callout, design: .rounded, weight: .medium))
                        .monospacedDigit().fixedSize().foregroundStyle(.secondary)
                }
            }
        }
        .frame(maxWidth: .infinity, minHeight: compact ? 28 : size == .small ? 18 : 22)
        .padding(.horizontal, compact ? 0 : 4)
        .contentShape(Rectangle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(title)
        .help(title)
        .simultaneousGesture(
            TapGesture().onEnded {
                if m.route.page == page && m.item != nil { m.navigate(Route(page: page)) }
            }
        )
        .tag(page)
    }

    private var accountName: String {
        if m.db.mailboxes.count > 1 { return "All accounts" }
        if let email = m.db.mailboxes.first?.email { return m.photos.google[email]?.profile?.name ?? email }
        return m.db.connections.isEmpty && m.db.preferences.showSample ? "Sample inbox" : "Connections"
    }

    private var accountStatus: String {
        if !m.issues.isEmpty { return "Check connections" }
        if !m.syncing.isEmpty { return "Syncing…" }
        if !m.db.mailboxes.isEmpty && m.db.activeMailboxes.isEmpty { return "Gmail paused" }
        if m.db.mailboxes.count > 1 { return "\(m.db.mailboxes.count) Gmail accounts" }
        if let email = m.db.mailboxes.first?.email { return email }
        return m.db.connections.isEmpty ? "Connect apps" : "\(m.db.connections.count) connected"
    }

    private var footer: some View {
        let layout = compact ? AnyLayout(VStackLayout(spacing: 4)) : AnyLayout(HStackLayout(spacing: 0))
        return layout {
            Button {
                m.showSettings(.connections)
            } label: {
                HStack(spacing: 9) {
                    Group {
                        if m.db.mailboxes.count == 1, let email = m.db.mailboxes.first?.email {
                            ContactAvatar(name: accountName, email: email, size: compact ? 25 : 29)
                        } else {
                            SidebarIcon.connections.image
                        }
                    }
                    .overlay(alignment: .topTrailing) {
                        if !m.issues.isEmpty {
                            Circle().fill(.orange).frame(width: 6, height: 6).offset(x: 4, y: -2)
                        }
                    }
                    if !compact {
                        VStack(alignment: .leading, spacing: 1) {
                            Text(accountName).fontWeight(.medium).truncationMode(.middle)
                            if accountStatus != accountName {
                                Text(accountStatus).font(.callout).foregroundStyle(.secondary).truncationMode(.middle)
                            }
                        }.lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                .frame(width: compact ? 36 : nil, height: compact ? 32 : 46)
                .padding(.leading, compact ? 0 : 10)
            }
            .buttonStyle(Hover())
            .help("Connections  ⌘4\n\(accountStatus)")
            .accessibilityLabel("Connections").accessibilityValue(accountStatus)
            SettingsLink {
                SidebarIcon.settings.image.frame(width: 36, height: 32)
            }
            .buttonStyle(Hover())
            .help("Settings  ⌘,").accessibilityLabel("Settings")
        }
        .foregroundStyle(.primary).opacity(0.8)
    }
}
