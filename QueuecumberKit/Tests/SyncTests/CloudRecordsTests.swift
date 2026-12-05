// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import CloudKit
import Foundation
import Storage
import Sync
import Testing

struct CloudRecordsTests {
    private let now = Date(timeIntervalSince1970: 1_796_191_200)

    private func roundTrip(_ payload: SyncPayload) throws -> (SyncPayload, Date) {
        let record = CloudRecords.record(payload.recordType, payload.recordID, systemFields: nil)
        CloudRecords.fill(record, with: payload, changedAt: now)
        return try #require(CloudRecords.payload(from: record))
    }

    @Test func recordNamesCarryTheType() throws {
        let id = CloudRecords.recordID(.playState, "abc:def")
        #expect(id.recordName == "playState/abc:def")
        #expect(id.zoneID == CloudRecords.zoneID)
        let parsed = try #require(CloudRecords.parse(id))
        #expect(parsed.type == .playState)
        #expect(parsed.id == "abc:def")
        #expect(CloudRecords.parse(CKRecord.ID(recordName: "nonsense", zoneID: CloudRecords.zoneID)) == nil)
        #expect(CloudRecords.parse(CKRecord.ID(recordName: "episode/x", zoneID: CloudRecords.zoneID)) == nil)
    }

    @Test func everyKindSurvivesTheTrip() throws {
        let payloads: [SyncPayload] = [
            .podcast(SyncedShow(
                key: "show", feedURL: URL(string: "https://user:token@example.com/feed?key=secret")!, title: "Pickled Thoughts",
                subscribedAt: now, unsubscribedAt: now.addingTimeInterval(60), downloadPolicy: .always,
                alwaysMaxEpisodes: 5, playbackSpeed: 1.5
            )),
            .playState(PlayState(episodeKey: "show:ep", position: 123.5, completedAt: now, lastPlayedAt: now)),
            .playState(PlayState(episodeKey: "show:ep2")),
            .listeningEvent(ListeningEvent(id: "e1", episodeKey: "show:ep", podcastKey: "show", kind: .dismissed, at: now, position: 30)),
            .listeningEvent(ListeningEvent(
                id: "e2", episodeKey: "show:ep", podcastKey: "show", kind: .switched, at: now, position: 1800,
                duration: 3600, source: .carPlay, queuePosition: 4, queueReason: "explore", speed: 1.5,
                route: .carPlay, device: .phone, timeZone: "Europe/Copenhagen"
            )),
            .sharedQueue([SyncedQueueEntry(episodeKey: "a", origin: .manual, pinned: true), SyncedQueueEntry(episodeKey: "b")]),
        ]
        for payload in payloads {
            let (back, changedAt) = try roundTrip(payload)
            #expect(back == payload)
            #expect(changedAt == now)
        }
    }

    @Test func everyFieldIsEncrypted() {
        let record = CloudRecords.record(.podcast, "show", systemFields: nil)
        CloudRecords.fill(record, with: .podcast(SyncedShow(
            key: "show", feedURL: URL(string: "https://example.com/private?token=1")!, title: "x", subscribedAt: now
        )), changedAt: now)
        // allKeys() lists encrypted keys too, so check they're all there.
        #expect(Set(record.encryptedValues.allKeys()) == [
            "changedAt", "feedURL", "title", "subscribedAt", "downloadPolicy", "alwaysMaxEpisodes", "playbackSpeed",
        ])
        #expect(record.recordType == "Subscription")
    }

    @Test func unreadableRecordsAreSkipped() {
        let record = CloudRecords.record(.listeningEvent, "e1", systemFields: nil)
        CloudRecords.fill(record, with: .listeningEvent(ListeningEvent(
            id: "e1", episodeKey: "x", podcastKey: "p", kind: .started, at: now
        )), changedAt: now)
        record.encryptedValues["kind"] = "somethingNewer"
        #expect(CloudRecords.payload(from: record) == nil)
    }

    @Test func unknownContextIsLeftOutButTheEventKept() throws {
        let record = CloudRecords.record(.listeningEvent, "e1", systemFields: nil)
        CloudRecords.fill(record, with: .listeningEvent(ListeningEvent(
            id: "e1", episodeKey: "x", podcastKey: "p", kind: .started, at: now, source: .upNext, route: .speaker
        )), changedAt: now)
        record.encryptedValues["route"] = "somethingNewer"
        guard case let .listeningEvent(event)? = CloudRecords.payload(from: record)?.payload else {
            Issue.record("event dropped")
            return
        }
        #expect(event.route == nil)
        #expect(event.source == .upNext)
    }

    @Test func savedSystemFieldsAreReused() {
        let record = CloudRecords.record(.playState, "ep", systemFields: nil)
        let fields = CloudRecords.systemFields(of: record)
        let again = CloudRecords.record(.playState, "ep", systemFields: fields)
        #expect(again.recordID == record.recordID)
        #expect(again.recordType == "PlayState")
        // Fields saved for another record aren't used.
        let other = CloudRecords.record(.playState, "other", systemFields: fields)
        #expect(other.recordID.recordName == "playState/other")
    }
}
