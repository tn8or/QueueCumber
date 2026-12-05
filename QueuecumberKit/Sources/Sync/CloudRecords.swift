// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import CloudKit
import Foundation
import Storage

/// How synced records look in CloudKit. Every field is stored encrypted
/// (`encryptedValues`): feed addresses of paid shows carry their access
/// token, and listening history is nobody else's business. The schema is
/// in `cloudkit/schema.ckdb`.
public enum CloudRecords {
    public static let zoneID = CKRecordZone.ID(zoneName: "Library", ownerName: CKCurrentUserDefaultName)

    static func recordType(_ type: SyncRecordType) -> CKRecord.RecordType {
        switch type {
        case .podcast: "Subscription"
        case .playState: "PlayState"
        case .listeningEvent: "ListeningEvent"
        case .sharedQueue: "SharedQueue"
        }
    }

    /// "<type>/<id>", so the type can be told from the ID alone.
    public static func recordID(_ type: SyncRecordType, _ id: String) -> CKRecord.ID {
        CKRecord.ID(recordName: "\(type.rawValue)/\(id)", zoneID: zoneID)
    }

    public static func parse(_ recordID: CKRecord.ID) -> (type: SyncRecordType, id: String)? {
        let name = recordID.recordName
        guard let slash = name.firstIndex(of: "/"),
              let type = SyncRecordType(rawValue: String(name[..<slash]))
        else { return nil }
        let id = String(name[name.index(after: slash)...])
        return id.isEmpty ? nil : (type, id)
    }

    /// A record ready to fill: rebuilt from CloudKit's saved fields when the
    /// record has been saved before, so the save isn't seen as a conflict.
    public static func record(_ type: SyncRecordType, _ id: String, systemFields: Data?) -> CKRecord {
        if let systemFields, let coder = try? NSKeyedUnarchiver(forReadingFrom: systemFields) {
            coder.requiresSecureCoding = true
            let record = CKRecord(coder: coder)
            coder.finishDecoding()
            if let record, record.recordID == recordID(type, id) { return record }
        }
        return CKRecord(recordType: recordType(type), recordID: recordID(type, id))
    }

    public static func systemFields(of record: CKRecord) -> Data {
        let coder = NSKeyedArchiver(requiringSecureCoding: true)
        record.encodeSystemFields(with: coder)
        coder.finishEncoding()
        return coder.encodedData
    }

    // MARK: Fields

    public static func fill(_ record: CKRecord, with payload: SyncPayload, changedAt: Date) {
        let values = record.encryptedValues
        values["changedAt"] = changedAt
        switch payload {
        case let .podcast(show):
            values["feedURL"] = show.feedURL.absoluteString
            values["title"] = show.title
            values["subscribedAt"] = show.subscribedAt
            values["unsubscribedAt"] = show.unsubscribedAt
            values["downloadPolicy"] = show.downloadPolicy.rawValue
            values["alwaysMaxEpisodes"] = show.alwaysMaxEpisodes
            values["playbackSpeed"] = show.playbackSpeed
        case let .playState(state):
            values["episodeKey"] = state.episodeKey
            values["position"] = state.position
            values["completedAt"] = state.completedAt
            values["lastPlayedAt"] = state.lastPlayedAt
        case let .listeningEvent(event):
            values["episodeKey"] = event.episodeKey
            values["podcastKey"] = event.podcastKey
            values["kind"] = event.kind.rawValue
            values["at"] = event.at
            values["position"] = event.position
            values["duration"] = event.duration
            values["source"] = event.source?.rawValue
            values["queuePosition"] = event.queuePosition
            values["queueReason"] = event.queueReason
            values["speed"] = event.speed
            values["route"] = event.route?.rawValue
            values["device"] = event.device?.rawValue
            values["timeZone"] = event.timeZone
        case let .sharedQueue(entries):
            values["entries"] = try? JSONEncoder().encode(entries)
        }
    }

    /// The record's contents and when they were changed, or nil when the
    /// record can't be read (made by a newer version of the app, say).
    public static func payload(from record: CKRecord) -> (payload: SyncPayload, changedAt: Date)? {
        guard let (type, id) = parse(record.recordID) else { return nil }
        let values = record.encryptedValues
        guard let changedAt: Date = values["changedAt"] else { return nil }

        let payload: SyncPayload
        switch type {
        case .podcast:
            guard let address: String = values["feedURL"], let feedURL = URL(string: address),
                  let subscribedAt: Date = values["subscribedAt"]
            else { return nil }
            payload = .podcast(SyncedShow(
                key: id,
                feedURL: feedURL,
                title: values["title"] ?? feedURL.host() ?? address,
                subscribedAt: subscribedAt,
                unsubscribedAt: values["unsubscribedAt"],
                downloadPolicy: (values["downloadPolicy"] as String?).flatMap(DownloadPolicy.init(rawValue:)) ?? .followQueue,
                alwaysMaxEpisodes: values["alwaysMaxEpisodes"] ?? 3,
                playbackSpeed: values["playbackSpeed"] ?? 1.0
            ))
        case .playState:
            payload = .playState(PlayState(
                episodeKey: id,
                position: values["position"] ?? 0,
                completedAt: values["completedAt"],
                lastPlayedAt: values["lastPlayedAt"]
            ))
        case .listeningEvent:
            guard let episodeKey: String = values["episodeKey"], let podcastKey: String = values["podcastKey"],
                  let kind = (values["kind"] as String?).flatMap(ListeningEventKind.init(rawValue:)),
                  let at: Date = values["at"]
            else { return nil }
            // Context a newer app version may fill with values this one
            // doesn't know is left out rather than dropping the event.
            payload = .listeningEvent(ListeningEvent(
                id: id, episodeKey: episodeKey, podcastKey: podcastKey, kind: kind, at: at, position: values["position"],
                duration: values["duration"],
                source: (values["source"] as String?).flatMap(ListeningSource.init(rawValue:)),
                queuePosition: values["queuePosition"],
                queueReason: values["queueReason"],
                speed: values["speed"],
                route: (values["route"] as String?).flatMap(AudioRoute.init(rawValue:)),
                device: (values["device"] as String?).flatMap(DeviceKind.init(rawValue:)),
                timeZone: values["timeZone"]
            ))
        case .sharedQueue:
            guard let data: Data = values["entries"],
                  let entries = try? JSONDecoder().decode([SyncedQueueEntry].self, from: data)
            else { return nil }
            payload = .sharedQueue(entries)
        }
        return (payload, changedAt)
    }
}
