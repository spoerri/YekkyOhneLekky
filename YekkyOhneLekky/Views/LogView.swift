import Foundation
import OSLog
import SwiftUI
import UIKit
import SwiftData

struct LogView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var modelContext
    @State private var showDeleteConfirmation = false
    @Query(sort: \AlarmLogger.AlarmLog.date, order: .reverse) private var logs: [AlarmLogger.AlarmLog]
//    let logs: [OSLogEntryLog]

    init() {
//        let logStore = try! OSLogStore(scope: .currentProcessIdentifier)
//        self.logs = try! logStore.getEntries(
//            at: logStore.position(timeIntervalSinceEnd: 7*24*60*60),
//            matching: NSPredicate(format: "subsystem = \"\(Logger.subsystem)\"")
//        ).compactMap({ $0 as? OSLogEntryLog })
    }

    var body: some View {
        List(logs, id: \.self) { log in
            VStack(alignment: .leading) {
                Text(log.date, format: .dateTime).bold()
                Text(log.composedMessage)
            }
        }
        HStack {
            Spacer()
            Button("Delete All Data") {
                showDeleteConfirmation = true
            }
            .alert("Delete all alarms and logs?", isPresented: $showDeleteConfirmation) {
                Button("Delete", role: .destructive) {
                    Task { @MainActor in
                        await deleteAllData()
                    }
                }
                Button("Cancel", role: .cancel) { }
            } message: {
                Text("Your alarms will go back to their original settings, and none will ring until you enable them again.")
            }
            Spacer()
            Button("Dismiss") {
                dismiss()
            }
            Spacer()
            Button("Copy") {
                UIPasteboard.general.string = logs.map { $0.date.formatted() + ": " + $0.composedMessage }.joined(separator: "\n")
            }
            Spacer()
        }
    }
    
    //Object by object rather than with ModelContainer.deleteAllData(), which erases the store from under the alarm list and AlarmActor, crashing them
    private func deleteAllData() async {
        do {
            try await SchedulingPause.run {
                try AlarmLogic.cancelAll(modelContext)
                for alarm in try modelContext.fetch(FetchDescriptor<AlarmModel>()) {
                    modelContext.delete(alarm)
                }
                for log in try modelContext.fetch(FetchDescriptor<AlarmLogger.AlarmLog>()) {
                    modelContext.delete(log)
                }
                try modelContext.save() //before making the new ones, which have the same unique names
                let now = Testable.Date()
                try await AlarmLogic.initializeAlarms(AlarmModel.day(now), modelContext)
                try modelContext.save()
                AlarmLogic.publishUpcoming(now, modelContext)
            }
        } catch {
            AlarmLogger.shared.error("Couldn't delete all data: \(error)")
        }
    }
}
