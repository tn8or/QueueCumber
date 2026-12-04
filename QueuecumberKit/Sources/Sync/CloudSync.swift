// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import CloudKit
import Foundation
import os
import Storage
import Synchronization

/// Syncs the library with the user's private iCloud database through
/// `CKSyncEngine` (see "Sync" in docs/ARCHITECTURE.md). The library notes
/// what changed; this sends it, and applies what other devices sent.
// State lives in a Mutex; the rest is immutable.
public final class CloudSync: CKSyncEngineDelegate, @unchecked Sendable {
    public static let containerIdentifier = "iCloud.dk.queuecumber.app"
    static let engineStateKey = "engineState"

    /// Why iCloud sync turned itself off.
    public enum StopReason: Sendable {
        /// The iCloud data was removed, from another device or in the
        /// iCloud settings.
        case iCloudDataRemoved
    }

    private struct State {
        var engine: CKSyncEngine?
        var observation: SyncObservation?
        /// The change each record being sent was built from.
        var inFlight: [CKRecord.ID: SyncChange] = [:]
        /// Records CloudKit refused for good; not retried until next launch.
        var refused: Set<CKRecord.ID> = []
        var shareQueue: Bool
        var lastError: String?
        /// A look at the library's pending changes is already on its way.
        var scheduleQueued = false
        /// Set by `stop()`. Events still arriving from a stopped engine are
        /// ignored, so they can't write its state back after a reset.
        var stopped = false
        /// The outcome of "Remove iCloud Data": nil until the engine reports
        /// it, then nil on success or the error in words.
        var zoneDeletion: String??
    }

    /// Thrown when iCloud didn't delete the data.
    public struct RemovalFailed: Error, Sendable {
        public let reason: String
    }

    private let library: Library
    private let container: CKContainer
    private let state: Mutex<State>
    private let onRemoteChange: @Sendable () -> Void
    private let onStop: @Sendable (StopReason) -> Void
    private let log = Logger(subsystem: "dk.queuecumber.app", category: "sync")

    /// - Parameters:
    ///   - shareQueue: whether this device shares its queue with the others.
    ///   - onRemoteChange: called after changes from another device were
    ///     applied, on no particular thread.
    ///   - onStop: called when sync turned itself off.
    public init(
        library: Library,
        shareQueue: Bool,
        onRemoteChange: @escaping @Sendable () -> Void,
        onStop: @escaping @Sendable (StopReason) -> Void
    ) {
        self.library = library
        self.container = CKContainer(identifier: Self.containerIdentifier)
        self.state = Mutex(State(shareQueue: shareQueue))
        self.onRemoteChange = onRemoteChange
        self.onStop = onStop
    }

    /// The last error from iCloud, in words, for Settings.
    public var lastError: String? { state.withLock { $0.lastError } }

    // MARK: Starting and stopping

    public func start() {
        let saved = (try? library.syncValue(Self.engineStateKey))
            .flatMap { try? JSONDecoder().decode(CKSyncEngine.State.Serialization.self, from: $0) }
        let configuration = CKSyncEngine.Configuration(
            database: container.privateCloudDatabase, stateSerialization: saved, delegate: self
        )
        let engine = CKSyncEngine(configuration)
        state.withLock {
            $0.engine = engine
            $0.stopped = false
        }
        if saved == nil {
            // First run on this device (or after a reset): make the zone and
            // send everything.
            engine.state.add(pendingDatabaseChanges: [.saveZone(CKRecordZone(zoneID: CloudRecords.zoneID))])
            try? library.queueEverythingForSync()
        }
        let observation = library.observeSyncChanges { [weak self] in self?.requestSchedule() }
        state.withLock { $0.observation = observation }
        schedulePending()
    }

    /// Stops syncing. What's on the device stays.
    public func stop() {
        let engine = state.withLock { state -> CKSyncEngine? in
            state.observation?.cancel()
            state.observation = nil
            state.stopped = true
            defer { state.engine = nil }
            return state.engine
        }
        if let engine {
            Task { await engine.cancelOperations() }
        }
    }

    /// Checks iCloud for changes now, for when the app comes to the front.
    public func fetchChanges() async {
        guard let engine = state.withLock({ $0.engine }) else { return }
        try? await engine.fetchChanges()
    }

    /// Sends what's waiting now, rather than when the engine gets to it.
    public func sendChanges() async {
        guard let engine = state.withLock({ $0.engine }) else { return }
        try? await engine.sendChanges()
    }

    public func setShareQueue(_ on: Bool) async {
        let engine = state.withLock { state -> CKSyncEngine? in
            state.shareQueue = on
            return state.engine
        }
        guard on else {
            // Anything of the queue already handed to the engine stays here.
            let id = CloudRecords.recordID(.sharedQueue, SyncRecordType.sharedQueueID)
            engine?.state.remove(pendingRecordZoneChanges: [.saveRecord(id), .deleteRecord(id)])
            return
        }
        // Join the shared queue if there is one; otherwise this device's
        // queue becomes it.
        let id = CloudRecords.recordID(.sharedQueue, SyncRecordType.sharedQueueID)
        for attempt in 0..<5 {
            do {
                let record = try await container.privateCloudDatabase.record(for: id)
                apply(record)
                onRemoteChange()
                return
            } catch let error as CKError where error.code == .unknownItem || error.code == .zoneNotFound {
                // No shared queue yet: this device's becomes it. It's dated
                // long ago, so one that turns up meanwhile still wins.
                try? library.queueSharedQueueForSync()
                return
            } catch {
                // Offline or iCloud busy: don't guess, try again.
                state.withLock { $0.lastError = error.localizedDescription }
                try? await Task.sleep(for: .seconds(10 << attempt))
                guard state.withLock({ $0.shareQueue && $0.engine != nil }) else { return }
            }
        }
    }

    /// Deletes everything this app keeps in iCloud and stops syncing. The
    /// other devices stop syncing too when they notice.
    public func removeICloudData() async throws {
        guard let engine = state.withLock({ $0.engine }) else { return }
        state.withLock { $0.zoneDeletion = nil }
        engine.state.add(pendingDatabaseChanges: [.deleteZone(CloudRecords.zoneID)])
        try await engine.sendChanges()
        // sendChanges() doesn't throw for a failed deletion; the engine
        // reports it as an event, handled before sendChanges() returns.
        switch state.withLock({ $0.zoneDeletion }) {
        case .some(.none):
            break
        case let .some(.some(reason)):
            throw RemovalFailed(reason: reason)
        case .none:
            throw RemovalFailed(reason: "iCloud didn't confirm the deletion.")
        }
        stop()
        try library.resetSync()
    }

    /// The iCloud account status, for Settings.
    public func accountStatus() async -> CKAccountStatus {
        (try? await container.accountStatus()) ?? .couldNotDetermine
    }

    // MARK: Sending

    /// Runs `schedulePending` shortly, once for a burst of changes (sending
    /// a batch marks each record sent in its own transaction).
    private func requestSchedule() {
        let first = state.withLock { state -> Bool in
            defer { state.scheduleQueued = true }
            return !state.scheduleQueued
        }
        guard first else { return }
        Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(500))
            self?.state.withLock { $0.scheduleQueued = false }
            self?.schedulePending()
        }
    }

    /// Tells the engine about every change the library has waiting.
    private func schedulePending() {
        guard let engine = state.withLock({ $0.engine }) else { return }
        let shareQueue = state.withLock { $0.shareQueue }
        let changes = (try? library.pendingChanges(limit: 1000)) ?? []
        var saves: [CKSyncEngine.PendingRecordZoneChange] = []
        var deletes: [CKSyncEngine.PendingRecordZoneChange] = []
        for change in changes {
            if change.recordType == .sharedQueue && !shareQueue {
                try? library.markSent(change)
                continue
            }
            let id = CloudRecords.recordID(change.recordType, change.recordID)
            guard !state.withLock({ $0.refused.contains(id) }) else { continue }
            if (try? library.payload(for: change)) != nil {
                saves.append(.saveRecord(id))
            } else {
                deletes.append(.deleteRecord(id))
            }
        }
        // A record deleted and made again (or the other way round) shouldn't
        // have both waiting.
        engine.state.remove(pendingRecordZoneChanges: saves.map { change in
            if case let .saveRecord(id) = change { return .deleteRecord(id) }
            return change
        })
        engine.state.remove(pendingRecordZoneChanges: deletes.map { change in
            if case let .deleteRecord(id) = change { return .saveRecord(id) }
            return change
        })
        engine.state.add(pendingRecordZoneChanges: saves + deletes)
    }

    public func nextRecordZoneChangeBatch(
        _ context: CKSyncEngine.SendChangesContext, syncEngine: CKSyncEngine
    ) async -> CKSyncEngine.RecordZoneChangeBatch? {
        let scope = context.options.scope
        let pending = syncEngine.state.pendingRecordZoneChanges.filter { scope.contains($0) }
        return await CKSyncEngine.RecordZoneChangeBatch(pendingChanges: pending) { [self] recordID in
            record(for: recordID)
        }
    }

    /// The record to send for `recordID`, or nil when nothing is waiting
    /// for it any more (the engine then drops it).
    private func record(for recordID: CKRecord.ID) -> CKRecord? {
        guard let (type, id) = CloudRecords.parse(recordID),
              type != .sharedQueue || state.withLock({ $0.shareQueue }),
              let change = try? library.pendingChange(type, id),
              let payload = try? library.payload(for: change)
        else { return nil }
        let record = CloudRecords.record(type, id, systemFields: try? library.systemFields(type, id))
        CloudRecords.fill(record, with: payload, changedAt: change.changedAt)
        state.withLock { $0.inFlight[recordID] = change }
        return record
    }

    // MARK: Events

    public func handleEvent(_ event: CKSyncEngine.Event, syncEngine: CKSyncEngine) async {
        let current = state.withLock { state -> Bool in
            !state.stopped && (state.engine == nil || state.engine === syncEngine)
        }
        guard current else { return }
        switch event {
        case let .stateUpdate(update):
            if let data = try? JSONEncoder().encode(update.stateSerialization) {
                try? library.setSyncValue(data, for: Self.engineStateKey)
            }

        case let .accountChange(change):
            switch change.changeType {
            case .signIn, .switchAccounts:
                // Start over against the new account, keeping what's here.
                try? library.resetSync()
                syncEngine.state.add(pendingDatabaseChanges: [.saveZone(CKRecordZone(zoneID: CloudRecords.zoneID))])
                schedulePending()
            case .signOut:
                try? library.resetSync()
            @unknown default:
                break
            }

        case let .fetchedDatabaseChanges(changes):
            for deletion in changes.deletions where deletion.zoneID == CloudRecords.zoneID {
                switch deletion.reason {
                case .encryptedDataReset:
                    // The user reset their iCloud Keychain: the encrypted
                    // data is gone, so send everything again.
                    try? library.resetSync()
                    syncEngine.state.add(pendingDatabaseChanges: [.saveZone(CKRecordZone(zoneID: CloudRecords.zoneID))])
                    schedulePending()
                default:
                    // Removed on another device or in the iCloud settings.
                    stop()
                    try? library.resetSync()
                    onStop(.iCloudDataRemoved)
                }
            }

        case let .fetchedRecordZoneChanges(changes):
            var changed = false
            for modification in changes.modifications {
                changed = apply(modification.record) || changed
            }
            for deletion in changes.deletions {
                guard let (type, id) = CloudRecords.parse(deletion.recordID) else { continue }
                try? library.setSystemFields(nil, type, id)
                if type == .sharedQueue { continue }
                changed = ((try? library.applyRemoteDeletion(type, id)) ?? false) || changed
            }
            if changed { onRemoteChange() }

        case let .sentRecordZoneChanges(sent):
            for record in sent.savedRecords {
                guard let (type, id) = CloudRecords.parse(record.recordID) else { continue }
                try? library.setSystemFields(CloudRecords.systemFields(of: record), type, id)
                if let change = state.withLock({ $0.inFlight.removeValue(forKey: record.recordID) }) {
                    try? library.markSent(change)
                }
            }
            for recordID in sent.deletedRecordIDs {
                guard let (type, id) = CloudRecords.parse(recordID) else { continue }
                try? library.setSystemFields(nil, type, id)
                // Only if it's still a deletion; it may have been made again.
                if let change = try? library.pendingChange(type, id), (try? library.payload(for: change)) == nil {
                    try? library.markSent(change)
                }
            }
            var remoteChanged = false
            for failure in sent.failedRecordSaves {
                remoteChanged = handle(failure, syncEngine: syncEngine) || remoteChanged
            }
            if remoteChanged { onRemoteChange() }
            schedulePending()

        case let .sentDatabaseChanges(sent):
            if sent.deletedZoneIDs.contains(CloudRecords.zoneID) {
                state.withLock { $0.zoneDeletion = .some(nil) }
            } else if let failure = sent.failedZoneDeletes[CloudRecords.zoneID] {
                state.withLock { $0.zoneDeletion = .some(failure.localizedDescription) }
            }

        default:
            break
        }
    }

    /// Applies a record from iCloud. Returns whether anything changed here.
    @discardableResult
    private func apply(_ record: CKRecord) -> Bool {
        guard let (type, id) = CloudRecords.parse(record.recordID) else { return false }
        try? library.setSystemFields(CloudRecords.systemFields(of: record), type, id)
        if type == .sharedQueue && !state.withLock({ $0.shareQueue }) { return false }
        guard let (payload, changedAt) = CloudRecords.payload(from: record) else {
            log.notice("Skipped a record this version can't read: \(record.recordType, privacy: .public)")
            return false
        }
        return (try? library.applyRemote(payload, changedAt: changedAt)) ?? false
    }

    /// Returns whether the failure brought in a newer version from iCloud.
    private func handle(_ failure: CKSyncEngine.Event.SentRecordZoneChanges.FailedRecordSave, syncEngine: CKSyncEngine) -> Bool {
        let recordID = failure.record.recordID
        state.withLock { _ = $0.inFlight.removeValue(forKey: recordID) }
        switch failure.error.code {
        case .serverRecordChanged:
            // Another device saved it first. The later change wins; if
            // that's ours, it stays waiting and goes out again on top of
            // the server's version.
            guard let server = failure.error.serverRecord else { return false }
            return apply(server)
        case .zoneNotFound:
            syncEngine.state.add(pendingDatabaseChanges: [.saveZone(CKRecordZone(zoneID: CloudRecords.zoneID))])
        case .unknownItem:
            // It was deleted on the server: save it as new.
            if let (type, id) = CloudRecords.parse(recordID) {
                try? library.setSystemFields(nil, type, id)
            }
        case .networkFailure, .networkUnavailable, .zoneBusy, .serviceUnavailable,
             .notAuthenticated, .operationCancelled, .requestRateLimited, .quotaExceeded:
            // The engine tries again by itself.
            break
        default:
            log.error("iCloud refused \(failure.record.recordType, privacy: .public): \(failure.error.localizedDescription, privacy: .public)")
            state.withLock {
                $0.refused.insert(recordID)
                $0.lastError = failure.error.localizedDescription
            }
            syncEngine.state.remove(pendingRecordZoneChanges: [.saveRecord(recordID)])
        }
        return false
    }
}
