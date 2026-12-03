// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation

/// Parses RSS `pubDate` values (RFC 822, with the usual real-world
/// variations). Create one per feed and reuse it for every item.
final class RFC822DateParser {
    private static let formats = [
        "EEE, dd MMM yyyy HH:mm:ss Z",
        "EEE, dd MMM yyyy HH:mm:ss zzz",
        "EEE, d MMM yyyy HH:mm:ss Z",
        "EEE, d MMM yyyy HH:mm:ss zzz",
        "dd MMM yyyy HH:mm:ss Z",
        "dd MMM yyyy HH:mm:ss zzz",
        "EEE, dd MMM yyyy HH:mm Z",
        "EEE, dd MMM yyyy HH:mm zzz",
    ]

    private let formatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        return formatter
    }()

    func parse(_ string: String) -> Date? {
        for format in Self.formats {
            formatter.dateFormat = format
            if let date = formatter.date(from: string) { return date }
        }
        return nil
    }
}

/// `<itunes:duration>`: plain seconds ("3600", "3600.5"), "MM:SS" or "HH:MM:SS".
enum ITunesDuration {
    static func parse(_ string: String) -> TimeInterval? {
        let parts = string.split(separator: ":", omittingEmptySubsequences: false)
        guard (1...3).contains(parts.count) else { return nil }
        var total: TimeInterval = 0
        for part in parts {
            // Plain digits with an optional decimal part only: rejects
            // "inf", "nan", exponents and hex, which Double(_:) accepts.
            guard part.wholeMatch(of: #/[0-9]+(\.[0-9]+)?/#) != nil,
                  let value = Double(part), value.isFinite
            else { return nil }
            total = total * 60 + value
        }
        return total > 0 && total.isFinite ? total : nil
    }
}
