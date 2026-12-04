// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import GRDB

/// Change tracking for iCloud sync (see "Sync" in docs/ARCHITECTURE.md).
///
/// Triggers note every change to a synced row in `syncChange`, whichever
/// code made it, so nothing can be forgotten. Changes that came from
/// iCloud are applied with `syncControl.applyingRemote` set, which the
/// triggers skip, so they aren't sent straight back.
enum SyncSchema {
    static func create(_ db: Database) throws {
        // One row per record waiting to be sent. `seq` grows with every
        // change, so a change made while a record was being sent is not
        // lost when the send finishes. `changedAt` is when the user made the
        // change, and decides conflicts: the later change wins.
        try db.create(table: "syncChange") { t in
            t.column("recordType", .text).notNull()
            t.column("recordID", .text).notNull()
            t.column("seq", .integer).notNull()
            t.column("changedAt", .datetime).notNull()
            t.primaryKey(["recordType", "recordID"])
        }

        // CloudKit's own bookkeeping for each record (its change tag), kept
        // so the next save of the same record isn't treated as a conflict.
        try db.create(table: "syncRecord") { t in
            t.column("recordType", .text).notNull()
            t.column("recordID", .text).notNull()
            t.column("systemFields", .blob).notNull()
            t.primaryKey(["recordType", "recordID"])
        }

        // Opaque values the sync engine keeps between launches.
        try db.create(table: "syncState") { t in
            t.primaryKey("key", .text)
            t.column("value", .blob).notNull()
        }

        try db.create(table: "syncControl") { t in
            t.primaryKey("id", .integer)
            t.column("applyingRemote", .boolean).notNull().defaults(to: false)
            t.column("changeCounter", .integer).notNull().defaults(to: 0)
        }
        try db.execute(sql: "INSERT INTO syncControl (id) VALUES (1)")

        for trigger in triggers {
            try db.execute(sql: trigger)
        }
    }

    /// Notes a change to one record. `id` is an SQL expression.
    private static func note(_ type: SyncRecordType, id: String) -> String {
        """
        UPDATE syncControl SET changeCounter = changeCounter + 1;
        INSERT INTO syncChange (recordType, recordID, seq, changedAt)
        VALUES ('\(type.rawValue)', \(id), (SELECT changeCounter FROM syncControl),
                strftime('%Y-%m-%d %H:%M:%f', 'now'))
        ON CONFLICT (recordType, recordID) DO UPDATE SET seq = excluded.seq, changedAt = excluded.changedAt;
        """
    }

    private static let local = "(SELECT applyingRemote FROM syncControl) = 0"

    private static func trigger(
        _ name: String, _ event: String, on table: String, when condition: String? = nil, _ body: String
    ) -> String {
        let when = [local, condition].compactMap(\.self).map { "(\($0))" }.joined(separator: " AND ")
        return """
        CREATE TRIGGER \(name) AFTER \(event) ON \(table) WHEN \(when)
        BEGIN
        \(body)
        END
        """
    }

    /// Whether any of `columns` differ between OLD and NEW.
    private static func changed(_ columns: [String]) -> String {
        columns.map { "OLD.\($0) IS NOT NEW.\($0)" }.joined(separator: " OR ")
    }

    private static var triggers: [String] {
        [
            // Shows: the subscription and the settings the user picks. The
            // details read from the feed are left out; each device fetches
            // the feed itself.
            trigger("sync_podcast_insert", "INSERT", on: "podcast", note(.podcast, id: "NEW.key")),
            trigger("sync_podcast_update", "UPDATE", on: "podcast",
                    when: changed(SyncedShow.trackedColumns), note(.podcast, id: "NEW.key")),
            trigger("sync_podcast_delete", "DELETE", on: "podcast", note(.podcast, id: "OLD.key")),

            trigger("sync_playState_insert", "INSERT", on: "playState", note(.playState, id: "NEW.episodeKey")),
            trigger("sync_playState_update", "UPDATE", on: "playState",
                    when: changed(["position", "completedAt", "lastPlayedAt"]), note(.playState, id: "NEW.episodeKey")),
            trigger("sync_playState_delete", "DELETE", on: "playState", note(.playState, id: "OLD.episodeKey")),

            // The history only ever grows.
            trigger("sync_listeningEvent_insert", "INSERT", on: "listeningEvent", note(.listeningEvent, id: "NEW.id")),

            // The whole queue is one record, for devices set to share it.
            // Whether it's sent is up to the sync, which knows the setting.
            trigger("sync_queueEntry_insert", "INSERT", on: "queueEntry", note(.sharedQueue, id: "'\(SyncRecordType.sharedQueueID)'")),
            trigger("sync_queueEntry_update", "UPDATE", on: "queueEntry",
                    when: changed(["position", "origin", "pinned"]), note(.sharedQueue, id: "'\(SyncRecordType.sharedQueueID)'")),
            trigger("sync_queueEntry_delete", "DELETE", on: "queueEntry", note(.sharedQueue, id: "'\(SyncRecordType.sharedQueueID)'")),
        ]
    }
}
