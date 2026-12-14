import Combine
import Sparkle
import SwiftUI

/// Only packaged builds with a configured feed start the updater.
/// Sparkle owns scheduling, signature verification, staging and installation.
@MainActor @Observable final class Updates {
    private var controller: SPUStandardUpdaterController?
    @ObservationIgnored private var observations = Set<AnyCancellable>()
    private(set) var canCheck = false
    private(set) var checks = false
    private(set) var downloads = false
    var configured: Bool { Bundle.main.object(forInfoDictionaryKey: "SUFeedURL") != nil }

    func start() {
        guard configured, controller == nil else { return }
        let driver = SPUStandardUpdaterController(startingUpdater: false, updaterDelegate: nil, userDriverDelegate: nil)
        controller = driver
        let updater = driver.updater
        if let previous = UserDefaults.standard.object(forKey: "checkUpdates") as? Bool {
            updater.automaticallyChecksForUpdates = previous
            UserDefaults.standard.removeObject(forKey: "checkUpdates")
        }
        driver.startUpdater()
        updater.publisher(for: \.canCheckForUpdates).sink { [weak self] in self?.canCheck = $0 }.store(
            in: &observations)
        updater.publisher(for: \.automaticallyChecksForUpdates).sink { [weak self] in self?.checks = $0 }.store(
            in: &observations)
        updater.publisher(for: \.automaticallyDownloadsUpdates).sink { [weak self] in self?.downloads = $0 }.store(
            in: &observations)
    }

    func check() { controller?.checkForUpdates(nil) }
    func enableChecks(_ enabled: Bool) { controller?.updater.automaticallyChecksForUpdates = enabled }
    func enableDownloads(_ enabled: Bool) { controller?.updater.automaticallyDownloadsUpdates = enabled }
}

struct UpdateSettings: View {
    var updates: Updates
    var body: some View {
        Section {
            Toggle(
                "Check for updates automatically",
                isOn: Binding(get: { updates.checks }, set: { updates.enableChecks($0) }))
            Toggle(
                "Download and install updates automatically",
                isOn: Binding(
                    get: { updates.checks && updates.downloads }, set: { updates.enableDownloads($0) }
                )
            ).disabled(!updates.checks)
            Button("Check for Updates…") { updates.check() }.disabled(!updates.canCheck)
        } header: {
            Text("Software updates")
        } footer: {
            Text(
                "Daybreak checks GitHub Releases every 12 hours while running. Sparkle verifies signed updates and can install them when you quit."
            )
        }
    }
}
