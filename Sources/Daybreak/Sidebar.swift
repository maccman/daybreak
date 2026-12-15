import DaybreakCore
import SwiftUI

struct Sidebar: View {
    let m: Model

    private var selection: Binding<Page?> {
        Binding(
            get: { m.route.page },
            set: { page in
                guard let page else { return }
                m.navigate(Route(page: page))
            })
    }

    var body: some View {
        let items = m.visibleItems
        let unread = items.filter { $0.inInbox && $0.unread }.count
        let turn = items.flatMap(\.followUps).filter { $0.section == .yourTurn }.count
        List(selection: selection) {
            row(.inbox, "tray.fill", .accentColor, count: unread)
            row(.followUps, "checklist", .orange, count: turn)
            row(.people, "person.2.fill", .indigo)
            Section {
                row(.workspace, "bookmark")
                row(.later, "clock")
                row(.archive, "archivebox")
            } header: {
                Text("Library").font(.callout.weight(.semibold)).foregroundStyle(.primary.opacity(0.62))
            }
        }
        .listStyle(.sidebar)
        .safeAreaInset(edge: .bottom, spacing: 0) { SidebarFooter(m: m) }
    }

    private func row(_ page: Page, _ symbol: String, _ tint: Color = .primary.opacity(0.6), count: Int = 0) -> some View
    {
        SidebarRow(page: page, symbol: symbol, tint: tint, count: count, selected: m.route.page == page)
            .contentShape(Rectangle())
            .simultaneousGesture(
                TapGesture().onEnded {
                    // Clicking the current mailbox again returns from an open thread.
                    if m.route.page == page && m.item != nil { m.navigate(Route(page: page)) }
                }
            )
            .tag(page)
    }
}

private struct SidebarRow: View {
    let page: Page
    let symbol: String
    let tint: Color
    let count: Int
    let selected: Bool
    @Environment(\.sidebarRowSize) private var size

    private var name: String {
        guard count > 0 else { return page.rawValue }
        let detail = page == .inbox ? "\(count) unread" : "\(count) awaiting you"
        return "\(page.rawValue), \(detail)"
    }

    var body: some View {
        HStack(spacing: 6) {
            Label {
                Text(page.rawValue).lineLimit(1)
            } icon: {
                let image = Image(systemName: symbol).symbolColorRenderingMode(.gradient)
                // Let the sidebar supply the emphasized and inactive selection colors.
                if selected {
                    image
                } else {
                    image.fontWeight(.medium).foregroundStyle(tint)
                }
            }
            Spacer(minLength: 0)
            if count > 0 {
                Text(count, format: .number)
                    .font(.system(.callout, design: .rounded, weight: .semibold))
                    .monospacedDigit().fixedSize()
                    .foregroundStyle(.primary.opacity(0.8))
                    .padding(.horizontal, 6).frame(minWidth: 21, minHeight: 18)
                    .background(.primary.opacity(0.10), in: .capsule)
            }
        }
        .frame(minHeight: 18)
        .padding(.vertical, size == .small ? 1 : 5)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(name)
    }
}

private struct SidebarFooter: View {
    let m: Model

    private var title: String {
        if m.db.accounts.isEmpty && m.db.preferences.showSample { return "Sample inbox" }
        return "Connections"
    }

    private var status: String {
        if !m.issues.isEmpty { return "Check setup" }
        if !m.syncing.isEmpty { return "Syncing…" }
        return m.db.accounts.isEmpty ? "Connect apps" : "\(m.db.accounts.count) connected"
    }

    var body: some View {
        HStack(spacing: 4) {
            Button {
                m.showSettings(.connections)
            } label: {
                HStack(spacing: 7) {
                    Image(nsImage: NSApp.applicationIconImage)
                        .resizable().frame(width: 37, height: 37).accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(title).font(.headline).truncationMode(.middle)
                        HStack(spacing: 4) {
                            if !m.issues.isEmpty {
                                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                            } else if !m.syncing.isEmpty {
                                ProgressView().controlSize(.mini)
                            }
                            Text(status)
                        }.font(.callout).foregroundStyle(.secondary)
                    }.lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
                }.padding(.leading, 5).padding(.trailing, 2).padding(.vertical, 6)
            }
            .buttonStyle(Hover())
            .help("Connections  ⌘4")
            .accessibilityLabel(title == "Connections" ? title : "Connections, \(title)")
            .accessibilityValue(status)

            SettingsLink {
                Label("Settings", systemImage: "gearshape")
                    .labelStyle(.iconOnly)
                    .font(.system(size: 15, weight: .medium))
                    .frame(width: 20, height: 20)
            }
            .buttonStyle(.glass).buttonBorderShape(.circle)
            .help("Settings  ⌘,")
        }
        .padding(.leading, 8).padding(.trailing, 15).padding(.bottom, 10)
    }
}
