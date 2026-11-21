import SwiftUI
import SwiftData
import AppIntents
import BackgroundTasks
import AlarmKit
import OSLog

extension Logger {
    static var subsystem = Bundle.main.bundleIdentifier!
    
    static nonisolated let shared = Logger(subsystem: subsystem, category: "MyCategory")
}

@main
struct YekkyOhneLekkyApp: App {
    @Environment(\.scenePhase) private var phase
    @State private var showAlert = false
    let container: ModelContainer
    let alarmActor: AlarmActor
    
    init() {
        do {
            container = try ModelContainer(for: AlarmModel.self, AlarmLogger.AlarmLog.self)
        } catch {
            let applicationSupportURL = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
            let storeURL = applicationSupportURL.appending(path: "default.store")
            
            do {
//                try FileManager.default.copyItem(at: storeURL, to: storeURL.appending(path: "bak")) //reason=Can't find or automatically infer mapping model for migration, NSUnderlyingError=0x600000ca9380 {Error Domain=NSCocoaErrorDomain Code=134190 "(null)" UserInfo={entity=AlarmModel, property=nextDayToFire, reason=Source and destination attribute types are incompatible}}
                try FileManager.default.removeItem(at: storeURL)
                //sqlite keeps uncommitted pages beside the store; left behind, they can stop the new store from opening
                try? FileManager.default.removeItem(at: URL(filePath: storeURL.path() + "-wal"))
                try? FileManager.default.removeItem(at: URL(filePath: storeURL.path() + "-shm"))
                container = try ModelContainer(for: AlarmModel.self, AlarmLogger.AlarmLog.self)
                AlarmLogger.shared.error("Remove persistence store")
                showAlert = true
            } catch {
                fatalError("Failed to initialize ModelContainer")
            }
        }
        alarmActor = AlarmActor(modelContainer: container)
        AlarmLogger.shared.modelContext = container.mainContext
        let alarmActorCopy = alarmActor
        AppDependencyManager.shared.add { alarmActorCopy }
        BackgroundRefresh.register(alarmActorCopy) //must be before launch finishes, which is after the App's init
    }
    
    var body: some Scene {
        WindowGroup {
            ContentView(showAlert: $showAlert)
                .task(id: phase) {
                    guard phase == .active else { return }
                    AlarmLogger.shared.info("running foreground task")
                    while !Task.isCancelled {
                        do {
                            try await alarmActor.scheduleNextAlarms()
                        } catch {
                            AlarmLogger.shared.error("scheduleNextAlarms failed: \(String(describing: error))")
                        }
                        try? await Task.sleep(for: BackgroundRefresh.interval)
                    }
                }
        }
        .modelContainer(container)
        .onChange(of: phase) { _, newPhase in
            if newPhase == .background {
                BackgroundRefresh.submit()
            }
        }
    }
}

enum BackgroundRefresh {
    //Both kinds are asked for, since iOS runs them in different conditions: processing tasks mostly when the phone is idle and charging (e.g. overnight), app refresh tasks briefly on battery too, as often as it thinks the app is used. Neither is guaranteed. Each kind needs its own identifier, listed in Info.plist's BGTaskSchedulerPermittedIdentifiers.
    nonisolated static let identifier = "YekkyOhneLekky.refresh" //processing
    nonisolated static let appRefreshIdentifier = "YekkyOhneLekky.appRefresh"
    nonisolated static let interval = Duration.seconds(3 * 60 * 60)
    //shorter, as app refresh runs are brief and the earliest time is only a floor: it gives iOS more chances, e.g. between a Shabbos alarm and the next day's
    nonisolated static let appRefreshInterval = Duration.seconds(60 * 60)
    
    //Registered with BGTaskScheduler directly: SwiftUI's .backgroundTask only handles app refresh tasks, not processing tasks, and registering an identifier twice crashes
    nonisolated static func register(_ alarmActor: AlarmActor) {
        for id in [identifier, appRefreshIdentifier] {
            let registered = BGTaskScheduler.shared.register(forTaskWithIdentifier: id, using: nil) { task in
                run(task, alarmActor)
            }
            if !registered {
                AlarmLogger.shared.error("Could not register bg task \(id)")
            }
        }
    }
    
    nonisolated private static func run(_ task: BGTask, _ alarmActor: AlarmActor) {
        submit() //request the next run first, so the chain continues even if iOS cuts this one short
        AlarmLogger.shared.info("running BACKGROUND task (\(task is BGProcessingTask ? "processing" : "app refresh"))")
        let completion = Completion(task)
        let work = Task {
            do {
                try await alarmActor.scheduleNextAlarms()
            } catch {
                AlarmLogger.shared.error("scheduleNextAlarms failed: \(String(describing: error))")
            }
            completion.complete(success: true)
        }
        task.expirationHandler = {
            AlarmLogger.shared.info("background task expired")
            work.cancel()
            completion.complete(success: false)
        }
    }
    
    //iOS wants setTaskCompleted exactly once, and the work and the expiration can race to it
    nonisolated private final class Completion: @unchecked Sendable {
        private let task: BGTask
        private let lock = NSLock()
        private var isDone = false
        
        init(_ task: BGTask) {
            self.task = task
        }
        
        func complete(success: Bool) {
            lock.lock()
            defer { lock.unlock() }
            if isDone {
                return
            }
            isDone = true
            task.setTaskCompleted(success: success)
        }
    }
    
    //Asks for the next run of each kind, replacing any already asked for
    nonisolated static func submit() {
        let processing = BGProcessingTaskRequest(identifier: identifier)
        //these are the default, but why not be explicit
        processing.requiresExternalPower = false
        processing.requiresNetworkConnectivity = false
        processing.earliestBeginDate = Date(timeIntervalSinceNow: interval / .seconds(1))
        
        let appRefresh = BGAppRefreshTaskRequest(identifier: appRefreshIdentifier)
        appRefresh.earliestBeginDate = Date(timeIntervalSinceNow: appRefreshInterval / .seconds(1))
        
        for request in [processing, appRefresh] as [BGTaskRequest] {
            do {
                try BGTaskScheduler.shared.submit(request)
            } catch {
                //e.g. Background App Refresh is off in Settings, or Low Power Mode is on, for the app refresh one
                AlarmLogger.shared.error("Could not submit bg task request \(request.identifier): \(String(describing: error))")
            }
        }
        BGTaskScheduler.shared.getPendingTaskRequests { pending in
            AlarmLogger.shared.info(pending.map { "\($0 is BGProcessingTaskRequest ? "processing" : "refresh") after \($0.earliestBeginDate?.formatted(date: .omitted, time: .shortened) ?? "?")" }.joined(separator: ", "))
        }
    }
}

public struct ScheduleNextAlarmsIntent: LiveActivityIntent {
    public static var title: LocalizedStringResource = "Schedule next YekkyOhneLekky alarm"
    public static var description = IntentDescription("Schedule next YekkyOhneLekky alarm")
    public static var openAppWhenRun = false
    @Dependency private var alarmActor: AlarmActor
    @Parameter(title: "Alarm ID") var alarmID: String? //TODO make this nonoptional
    
    public func perform() async throws -> some IntentResult {
        AlarmLogger.shared.info("running intent")
        do {
            if let alarmIdNonoptional = alarmID, let uuid = UUID(uuidString: alarmIdNonoptional) {
                try await alarmActor.dismissAlarm(withID: uuid)
            }
        } catch {
            AlarmLogger.shared.error("intent couldn't dismiss: \(String(describing: error))")
        }
        //even if dismissing failed: this is the main way the next alarm gets scheduled
        do {
            try await alarmActor.scheduleNextAlarms()
        } catch {
            AlarmLogger.shared.error("intent failed: \(String(describing: error))")
        }
        return .result()
    }

    public init() {
    }
    
    public init(alarmID: UUID) {
        self.alarmID = alarmID.uuidString
    }
}

enum AlarmError: Error, Sendable {
    case permissionDenied
    case ugh
}
