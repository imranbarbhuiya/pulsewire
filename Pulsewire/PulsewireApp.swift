import SwiftUI

@main
struct PulsewireApp: App {
    @StateObject private var healthManager = HealthKitManager.shared
    @StateObject private var syncManager = SyncManager.shared
    
    init() {
        BackgroundTaskManager.shared.registerBackgroundTasks()
    }
    
    var body: some Scene {
        WindowGroup {
            ContentView()
                .environmentObject(healthManager)
                .environmentObject(syncManager)
        }
    }
}
