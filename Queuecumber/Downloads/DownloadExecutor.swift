// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Downloads
import Foundation
import Storage

/// Carries out the download rules: runs the planner, deletes what it says
/// to delete, and hands transfers to a background `URLSession`, so they
/// carry on while the app is suspended or closed.
///
/// With "Wi-Fi only" on (the default), automatic downloads wait for Wi-Fi
/// (no cellular, no Low Data Mode); ones you start by hand use any
/// connection.
final class DownloadExecutor: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    static let sessionIdentifier = "dk.queuecumber.downloads"

    let folder: URL
    /// Called on a background queue when a download finishes or fails.
    var onChange: (@Sendable () -> Void)?

    private let library: Library
    private let userAgent: String
    private var session: URLSession!

    init(library: Library, appVersion: String) {
        self.library = library
        userAgent = "Queuecumber/\(appVersion)"
        folder = Self.makeFolder()
        super.init()

        let configuration = URLSessionConfiguration.background(withIdentifier: Self.sessionIdentifier)
        configuration.sessionSendsLaunchEvents = true
        configuration.isDiscretionary = false
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.urlCache = nil
        configuration.urlCredentialStorage = nil
        session = URLSession(configuration: configuration, delegate: self, delegateQueue: nil)
    }

    /// Application Support/Queuecumber/Downloads, left out of backups.
    private static func makeFolder() -> URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        var folder = base.appendingPathComponent("Queuecumber/Downloads", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? folder.setResourceValues(values)
        return folder
    }

    /// Where to play an episode from: its file when it has been downloaded.
    func localFile(for episodeKey: String) -> URL? {
        guard let name = try? library.downloadedFile(episodeKey) else { return nil }
        let file = folder.appendingPathComponent(name)
        return FileManager.default.fileExists(atPath: file.path) ? file : nil
    }

    /// Applies the rules to the current queue, then starts and cancels
    /// transfers to match. Call it serially (the app chains the calls).
    func run(queue: [String], settings: DownloadSettings = DownloadSettings()) async {
        if let plan = try? DownloadCoordinator.run(library: library, queue: queue, settings: settings) {
            for name in plan.filesToDelete {
                try? FileManager.default.removeItem(at: folder.appendingPathComponent(name))
            }
        }
        await reconcile(wifiOnly: settings.wifiOnly)
    }

    /// Deletes a downloaded file by name.
    func deleteFile(_ name: String) {
        try? FileManager.default.removeItem(at: folder.appendingPathComponent(name))
    }

    private func reconcile(wifiOnly: Bool) async {
        guard let records = try? library.downloads() else { return }
        let byKey = Dictionary(records.map { ($0.episodeKey, $0) }, uniquingKeysWith: { first, _ in first })

        var running: [String: URLSessionTask] = [:]
        for task in await session.allTasks where task.state == .running || task.state == .suspended {
            guard let parsed = Self.parse(task.taskDescription) else { continue }
            if let record = byKey[parsed.key], let started = parsed.anyNetwork,
               Self.needsRestart(startedOnAnyNetwork: started,
                                 nowAnyNetwork: Self.anyNetwork(record, wifiOnly: wifiOnly),
                                 bytesReceived: task.countOfBytesReceived) {
                task.cancel()
                continue
            }
            running[parsed.key] = task
        }
        let actions = DownloadReconciler.reconcile(records: records, running: Set(running.keys))
        for key in actions.cancel {
            running[key]?.cancel()
        }
        for key in actions.start {
            if let record = byKey[key] { start(record, wifiOnly: wifiOnly) }
        }
    }

    private func start(_ record: DownloadRecord, wifiOnly: Bool) {
        guard let episode = try? library.episode(record.episodeKey),
              let url = Self.secure(episode.enclosureURL)
        else {
            try? library.failDownload(record.episodeKey, at: Date())
            return
        }
        var request = URLRequest(url: url)
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        let anyNetwork = Self.anyNetwork(record, wifiOnly: wifiOnly)
        request.allowsExpensiveNetworkAccess = anyNetwork
        request.allowsConstrainedNetworkAccess = anyNetwork
        request.allowsCellularAccess = anyNetwork

        let task = session.downloadTask(with: request)
        task.taskDescription = Self.describe(record.episodeKey, anyNetwork: anyNetwork)
        if let length = episode.enclosureLength, length > 0 {
            task.countOfBytesClientExpectsToReceive = length
        }
        task.resume()
        try? library.markDownloading(record.episodeKey)
    }

    /// Manual downloads use any connection; automatic ones follow "Wi-Fi only".
    static func anyNetwork(_ record: DownloadRecord, wifiOnly: Bool) -> Bool {
        record.origin == .manual || !wifiOnly
    }

    /// A transfer remembers its episode and the network rule it started with.
    static func describe(_ episodeKey: String, anyNetwork: Bool) -> String {
        "\(episodeKey)\n\(anyNetwork ? "any" : "wifi")"
    }

    /// Whether a transfer must start over after the Wi-Fi setting changed.
    /// Stricter: yes, so it stops using mobile data. Looser: only while it's
    /// still waiting (nothing received), so progress on Wi-Fi isn't thrown away.
    static func needsRestart(startedOnAnyNetwork: Bool, nowAnyNetwork: Bool, bytesReceived: Int64) -> Bool {
        if startedOnAnyNetwork && !nowAnyNetwork { return true }
        if !startedOnAnyNetwork && nowAnyNetwork { return bytesReceived == 0 }
        return false
    }

    /// The episode key and, when recorded, the network rule of a transfer.
    static func parse(_ description: String?) -> (key: String, anyNetwork: Bool?)? {
        guard let description, !description.isEmpty else { return nil }
        guard let split = description.lastIndex(of: "\n") else {
            // Started before the rule was recorded: leave it as it is.
            return (description, nil)
        }
        return (String(description[..<split]), description[description.index(after: split)...] == "any")
    }

    /// Episode files are fetched over https only; http is tried as https.
    static func secure(_ url: URL) -> URL? {
        guard var components = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
        switch components.scheme?.lowercased() {
        case "https": return url
        case "http":
            components.scheme = "https"
            if components.port == 80 { components.port = nil }
            return components.url
        default: return nil
        }
    }

    // MARK: URLSessionDownloadDelegate

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        guard let key = Self.parse(downloadTask.taskDescription)?.key else { return }
        let now = Date()
        guard let http = downloadTask.response as? HTTPURLResponse, (200..<300).contains(http.statusCode),
              let episode = try? library.episode(key)
        else {
            try? library.failDownload(key, at: now)
            onChange?()
            return
        }
        // The temporary file is gone once this returns, so move it now.
        let name = DownloadReconciler.fileName(for: episode)
        let destination = folder.appendingPathComponent(name)
        do {
            try? FileManager.default.removeItem(at: destination)
            try FileManager.default.moveItem(at: location, to: destination)
        } catch {
            try? library.failDownload(key, at: now)
            onChange?()
            return
        }
        let size = (try? destination.resourceValues(forKeys: [.fileSizeKey]).fileSize).map(Int64.init) ?? 0
        let kept = (try? library.finishDownload(key, file: name, bytes: size, at: now)) ?? false
        if !kept {
            // No longer wanted while it downloaded.
            try? FileManager.default.removeItem(at: destination)
        }
        onChange?()
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: (any Error)?) {
        guard let error, let key = Self.parse(task.taskDescription)?.key else { return }
        // Cancelled because the rules removed it; its record is already gone.
        if (error as? URLError)?.code == .cancelled { return }
        try? library.failDownload(key, at: Date())
        onChange?()
    }
}
