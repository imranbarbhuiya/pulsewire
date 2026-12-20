import BackgroundTasks
import SwiftUI
import UIKit

@MainActor
enum BackgroundSyncScheduler {
    static var refreshTaskID: String {
        "\(Bundle.main.bundleIdentifier ?? "com.example.pulsewire").refresh"
    }

    static var processingTaskID: String {
        "\(Bundle.main.bundleIdentifier ?? "com.example.pulsewire").processing"
    }

    private static var registered = false

    static func register() {
        guard !registered else { return }
        registered = true

        // The launch handlers inherit @MainActor isolation, so they must run on the main queue;
        // a nil queue runs them on a background queue and trips Swift 6's executor check.
        BGTaskScheduler.shared.register(forTaskWithIdentifier: refreshTaskID, using: .main) { task in
            nonisolated(unsafe) let bgTask = task
            Task { @MainActor in
                await handle(bgTask, trigger: .backgroundRefresh)
            }
        }

        BGTaskScheduler.shared.register(forTaskWithIdentifier: processingTaskID, using: .main) { task in
            nonisolated(unsafe) let bgTask = task
            Task { @MainActor in
                await handle(bgTask, trigger: .backgroundProcessing)
            }
        }
    }

    static func scheduleRefresh(earliest: TimeInterval = 15 * 60) {
        let settings = AppSettings.shared
        guard settings.canSync, !settings.enabledMetrics.isEmpty else {
            BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: refreshTaskID)
            return
        }
        let request = BGAppRefreshTaskRequest(identifier: refreshTaskID)
        request.earliestBeginDate = Date(timeIntervalSinceNow: earliest)
        BGTaskScheduler.shared.submitTaskRequest(request) { _ in }
    }

    static func scheduleProcessing(earliest: TimeInterval = 5 * 60) {
        let settings = AppSettings.shared
        guard settings.canSync, !settings.enabledMetrics.isEmpty else {
            BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: processingTaskID)
            return
        }
        let request = BGProcessingTaskRequest(identifier: processingTaskID)
        request.requiresNetworkConnectivity = true
        request.requiresExternalPower = false
        request.earliestBeginDate = Date(timeIntervalSinceNow: earliest)
        BGTaskScheduler.shared.submitTaskRequest(request) { _ in }
    }

    private static func handle(_ task: BGTask, trigger: SyncTrigger) async {
        scheduleRefresh()

        var completed = false
        let finish: @MainActor (Bool) -> Void = { success in
            guard !completed else { return }
            completed = true
            task.setTaskCompleted(success: success)
        }

        let work = Task { @MainActor in
            await HealthKitManager.shared.updateObservers()
            try await SyncManager.shared.syncNow(trigger: trigger)
        }

        task.expirationHandler = {
            work.cancel()
            Task { @MainActor in
                scheduleProcessing(earliest: 5 * 60)
                finish(false)
            }
        }

        do {
            try await work.value
            finish(true)
        } catch {
            scheduleProcessing(earliest: 5 * 60)
            finish(false)
        }
    }
}

@MainActor
final class AppDelegate: NSObject, UIApplicationDelegate {
    func application(
        _ application: UIApplication,
        didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil
    ) -> Bool {
        BackgroundSyncScheduler.register()
        HealthKitManager.shared.startObservers()
        Task {
            await HealthKitManager.shared.updateObservers()
        }
        BackgroundSyncScheduler.scheduleRefresh()
        return true
    }

    func applicationDidEnterBackground(_ application: UIApplication) {
        BackgroundSyncScheduler.scheduleRefresh()
        if AppSettings.shared.pendingBackgroundSync {
            BackgroundSyncScheduler.scheduleProcessing(earliest: 5 * 60)
        }
    }

    func applicationProtectedDataDidBecomeAvailable(_ application: UIApplication) {
        let settings = AppSettings.shared
        guard settings.canSync, !settings.enabledMetrics.isEmpty else { return }
        Task {
            try? await SyncManager.shared.syncNow(trigger: .protectedDataAvailable)
        }
    }
}

@main
struct PulsewireApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            DuoAdaptiveLayout {
                ContentView()
            }
                .onChange(of: scenePhase, initial: true) { _, phase in
                    switch phase {
                    case .active:
                        Task {
                            await HealthKitManager.shared.updateObservers()
                            guard scenePhase == .active, !AppSettings.shared.enabledMetrics.isEmpty else { return }
                            if AppSettings.shared.canSync {
                                try? await SyncManager.shared.syncNow(trigger: .foreground)
                            } else {
                                await SyncManager.shared.refreshIfNeeded()
                            }
                        }
                    case .background:
                        BackgroundSyncScheduler.scheduleRefresh()
                        if AppSettings.shared.pendingBackgroundSync {
                            BackgroundSyncScheduler.scheduleProcessing(earliest: 5 * 60)
                        }
                    default:
                        break
                    }
                }
        }
    }
}
