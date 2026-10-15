import SwiftUI

@main
struct PulsewireApp: App {
    @Environment(\.scenePhase) private var scenePhase

    init() {
        HealthKitManager.shared.startObservers()
        Task { await HealthKitManager.shared.updateObservers() }
    }

    var body: some Scene {
        WindowGroup {
            ContentView()
                .onChange(of: scenePhase) { _, phase in
                    if phase == .active {
                        Task {
                            await HealthKitManager.shared.updateObservers()
                            if AppSettings.shared.isConfigured && !AppSettings.shared.enabledMetrics.isEmpty {
                                try? await SyncManager.shared.syncNow()
                            }
                        }
                    }
                }
                .onReceive(NotificationCenter.default.publisher(for: UIApplication.protectedDataDidBecomeAvailableNotification)) { _ in
                    Task { try? await SyncManager.shared.syncNow() }
                }
        }
    }
}
