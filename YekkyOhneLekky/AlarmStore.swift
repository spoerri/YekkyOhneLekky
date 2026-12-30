import Foundation
import OSLog
import SwiftData

//Opens the database. When it can't be opened, a failure that will pass (the phone hasn't been unlocked since it restarted, or it's full) has to be told apart from a store this version can't read: only the second is a reason to start over.
enum AlarmStore {
    static func open() -> (container: ModelContainer, wasReset: Bool) {
        do {
            return (try makeContainer(), false)
        } catch {
            Logger.shared.error("Couldn't open the store: \(String(describing: error), privacy: .public)")
        }
        
        //Asked of SwiftData rather than assumed: since the app joined an app group (for the widget), the store is in the group's folder, not Application Support
        let current = ModelConfiguration().url
        let beforeAppGroup = URL.applicationSupportDirectory.appending(path: "default.store") //set aside too, in case SwiftData copies it over again
        let stores = [current, beforeAppGroup].filter { FileManager.default.fileExists(atPath: $0.path(percentEncoded: false)) }
        
        guard isWritable(current.deletingLastPathComponent()) && stores.allSatisfy(isReadable) else {
            //Nobody can be looking at the app before the first unlock, so leave quietly, with the alarms untouched. Running on without them would be worse: AlarmLogic cancels any AlarmKit alarm it has no record of.
            Logger.shared.error("The store's files aren't accessible, exiting")
            exit(0)
        }
        
        do {
            for store in Set(stores) {
                try setAside(store)
            }
            return (try makeContainer(), true)
        } catch {
            fatalError("Failed to initialize ModelContainer: \(error)")
        }
    }
    
    private static func makeContainer() throws -> ModelContainer {
        return try ModelContainer(for: AlarmModel.self, AlarmLogger.AlarmLog.self)
    }
    
    nonisolated static func isReadable(_ file: URL) -> Bool {
        do {
            let handle = try FileHandle(forReadingFrom: file)
            defer { try? handle.close() }
            _ = try handle.read(upToCount: 1)
            return true
        } catch {
            return false
        }
    }
    
    nonisolated static func isWritable(_ folder: URL) -> Bool {
        let probe = folder.appending(path: "probe-" + UUID().uuidString)
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try Data([0]).write(to: probe)
            try FileManager.default.removeItem(at: probe)
            return true
        } catch {
            return false
        }
    }
    
    //Renames the store to .bak, replacing an earlier one, so it can still be recovered. sqlite keeps uncommitted pages in files beside the store; left behind, they can stop the new store from opening.
    nonisolated static func setAside(_ store: URL) throws {
        let path = store.path(percentEncoded: false)
        for suffix in ["", "-wal", "-shm"] {
            let backup = path + ".bak" + suffix
            if FileManager.default.fileExists(atPath: backup) {
                try FileManager.default.removeItem(atPath: backup)
            }
            if FileManager.default.fileExists(atPath: path + suffix) {
                try FileManager.default.moveItem(atPath: path + suffix, toPath: backup)
            }
        }
    }
}
