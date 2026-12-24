import BackgroundTasks
import Observation
import UIKit

/// Knows when the app was in the background, and keeps the screen on during an encode.
@MainActor
final class AppPresence {
    static let shared = AppPresence()
    private(set) var departures = 0

    private init() {
        NotificationCenter.default.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { AppPresence.shared.departures += 1 }
        }
    }

    func waitUntilActive() async throws {
        while UIApplication.shared.applicationState != .active { try await Task.sleep(for: .milliseconds(500)) }
    }

    func keepAwake(_ on: Bool) { UIApplication.shared.isIdleTimerDisabled = on }
}

/// From iOS 26 on, work started with a tap may go on in the background while the system shows its progress.
/// Earlier versions pause the encoder until the app is open again.
@MainActor @Observable
final class BackgroundActivity {
    static let shared = BackgroundActivity()
    private(set) var granted = false
    @ObservationIgnored private var task: BGTask?
    @ObservationIgnored private var run = 0
    @ObservationIgnored private var active = false
    @ObservationIgnored private var stop: (() -> Void)?

    func start(stop: @escaping () -> Void) {
        #if compiler(>=6.2)
        guard #available(iOS 26, *), let bundle = Bundle.main.bundleIdentifier else { return }
        run += 1
        active = true
        self.stop = stop
        let id = "\(bundle).encode.\(run)", current = run
        // The pattern for these identifiers is listed in Info.plist.
        guard BGTaskScheduler.shared.register(forTaskWithIdentifier: id, using: .main, launchHandler: { task in
            MainActor.assumeIsolated { BackgroundActivity.shared.begin(task, run: current) }
        }) else { return }
        let request = BGContinuedProcessingTaskRequest(identifier: id, title: "miFlicks", subtitle: "Encoding…")
        request.strategy = .fail
        do { try BGTaskScheduler.shared.submit(request) } catch {
            ActivityLog.app.write("No background time. \(error.localizedDescription)")
        }
        #endif
    }

    func update(_ workspace: Workspace) {
        #if compiler(>=6.2)
        guard #available(iOS 26, *), let task = task as? BGContinuedProcessingTask, workspace.batchCount > 0 else { return }
        let done = (Double(workspace.position - 1) + (workspace.progress ?? 0)) / Double(workspace.batchCount)
        task.progress.completedUnitCount = Int64(done * 1000)
        let name = workspace.items.first { $0.id == workspace.currentID }?.queueTitle ?? ""
        task.updateTitle("Encoding \(workspace.position) of \(workspace.batchCount)", subtitle: name)
        #endif
    }

    func finish(success: Bool) {
        task?.setTaskCompleted(success: success)
        task = nil
        active = false
        granted = false
        stop = nil
    }

    private func begin(_ task: BGTask, run: Int) {
        #if compiler(>=6.2)
        guard #available(iOS 26, *), let task = task as? BGContinuedProcessingTask else { return }
        guard active, run == self.run else { return task.setTaskCompleted(success: true) }
        self.task = task
        granted = true
        task.progress.totalUnitCount = 1000
        // Also called when the user stops the work from the system's progress view.
        task.expirationHandler = {
            Task { @MainActor in BackgroundActivity.shared.stop?() }
        }
        #endif
    }
}
