import AppKit
import Observation

@MainActor
@Observable
final class UpdateChecker {
    var hasUpdate: Bool { false }
    var latestVersion: String? { nil }
    var canCheckForUpdates: Bool { true }

    func startIfNeeded() {}

    func checkForUpdates() {
        guard let url = URL(string: "https://github.com/wang162190-ui/glow-island/releases") else { return }
        NSWorkspace.shared.open(url)
    }
}
