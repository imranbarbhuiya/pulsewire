import AppIntents
import Foundation

struct SyncHealthIntent: AppIntent {
    static var title: LocalizedStringResource = "Sync Health Now"
    static var description = IntentDescription("Sync your health data to your configured webhook immediately.")
    
    static var openAppWhenRun: Bool = false
    
    func perform() async throws -> some IntentResult {
        await SyncManager.shared.syncNow()
        return .result()
    }
}

struct PulsewireShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: SyncHealthIntent(),
            phrases: [
                "Sync my health data in \(.applicationName)",
                "Sync health with \(.applicationName)",
                "Update health data in \(.applicationName)"
            ],
            shortTitle: "Sync Health",
            systemImageName: "arrow.triangle.2.circlepath"
        )
    }
}
