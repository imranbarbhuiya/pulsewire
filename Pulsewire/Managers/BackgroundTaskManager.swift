import Foundation
import BackgroundTasks

class BackgroundTaskManager {
    static let shared = BackgroundTaskManager()
    
    private let taskIdentifier = "\(Bundle.main.bundleIdentifier ?? "com.example.pulsewire").healthsync"
    
    private init() {}
    
    func registerBackgroundTasks() {
        BGTaskScheduler.shared.register(forTaskWithIdentifier: taskIdentifier, using: nil) { task in
            self.handleBackgroundSync(task: task as! BGProcessingTask)
        }
    }
    
    func scheduleBackgroundSync() {
        let request = BGProcessingTaskRequest(identifier: taskIdentifier)
        request.requiresNetworkConnectivity = true
        request.requiresExternalPower = false
        request.earliestBeginDate = Date(timeIntervalSinceNow: 3600)
        
        do {
            try BGTaskScheduler.shared.submit(request)
            print("Background sync scheduled")
        } catch {
            print("Failed to schedule background sync: \(error.localizedDescription)")
        }
    }
    
    private func handleBackgroundSync(task: BGProcessingTask) {
        scheduleBackgroundSync()
        
        let syncTask = Task {
            await SyncManager.shared.syncNow()
        }
        
        task.expirationHandler = {
            syncTask.cancel()
        }
        
        Task {
            await syncTask.value
            task.setTaskCompleted(success: true)
        }
    }
}
