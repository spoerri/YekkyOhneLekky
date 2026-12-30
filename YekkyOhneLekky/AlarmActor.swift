import SwiftData
import AVFoundation
import AlarmKit
import OSLog

@ModelActor
actor AlarmActor {
    private var isBusy = false //something is using or changing the alarms
    private var isScheduling = false //a scheduleNextAlarms() is running or waiting its turn
    
    //Called from the foreground timer, the background refresh and the alarms' stop intent, which can overlap.
    //The actor alone doesn't stop that, since it's reentrant at every await.
    func scheduleNextAlarms() async throws {
        if isScheduling {
            AlarmLogger.shared.info("already running")
            return
        }
        isScheduling = true
        defer { isScheduling = false }
        try await waitForTurn() //rather than skipping, as when it's already scheduling: the foreground timer wouldn't try again for hours
        defer { isBusy = false }
        
        do {
            try await AlarmLogic.unscheduleAllIfTimeZoneChanged(modelContext)
        } catch {
            AlarmLogger.shared.error("Couldn't unschedule after a time zone change: \(error)")
        }
        let today = await Testable.Date()
        try await AlarmLogic.rescheduleAll(today, modelContext) //same context as below, so scheduleNext sees these changes and they get saved
        await AlarmLogic.scheduleNext(today, modelContext)
        try modelContext.save()
    }
    
    func dismissAlarm(withID id: UUID) async throws {
        try await waitForTurn()
        defer { isBusy = false }
        
        let today = await Testable.Date()
        try await AlarmLogic.dismissAlarm(withID: id, today, modelContext)
    }
    
    //see SchedulingPause
    func whilePaused(_ work: @MainActor @Sendable () async throws -> Void) async throws {
        try await waitForTurn()
        defer { isBusy = false }
        try await work()
    }
    
    //the caller has to set isBusy back to false when it's done
    private func waitForTurn() async throws {
        while isBusy {
            try await Task.sleep(for: .milliseconds(100))
        }
        isBusy = true
    }
}

//For UI changes that can delete alarms. The UI and AlarmActor have separate contexts, and SwiftData crashes when one touches a model that the other deleted, so these wait until the actor isn't holding any, and keep it from starting meanwhile.
//work mustn't call the actor's own methods: they'd wait for it forever.
@MainActor
enum SchedulingPause {
    static var alarmActor: AlarmActor?
    
    static func run(_ work: @MainActor @Sendable () async throws -> Void) async throws {
        guard let alarmActor else {
            try await work() //e.g. previews
            return
        }
        try await alarmActor.whilePaused(work)
    }
}
