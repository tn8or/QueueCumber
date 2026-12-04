// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation

/// Reads feed addresses out of an OPML file (the format podcast apps export
/// subscriptions in) or a pasted list of addresses.
public enum FeedListImport {
    /// The feed addresses in `data`: an OPML file, or text with one or more
    /// addresses. Duplicates (by their normalised form) are left out, and
    /// the order is kept.
    public static func addresses(in data: Data) -> [String] {
        // An OPML file goes to the XML parser as it is, so it's read in the
        // encoding its own declaration names (Latin-1, UTF-16 …).
        let outlines = OPMLReader.feedURLs(in: data)
        if !outlines.isEmpty { return valid(outlines) }
        let text = String(data: data, encoding: .utf8)
            ?? (data.starts(with: [0xFF, 0xFE]) || data.starts(with: [0xFE, 0xFF]) ? String(data: data, encoding: .utf16) : nil)
            ?? String(data: data, encoding: .isoLatin1)
        return text.map { addresses(in: $0) } ?? []
    }

    public static func addresses(in text: String) -> [String] {
        if text.range(of: "<opml", options: .caseInsensitive) != nil {
            return valid(OPMLReader.feedURLs(in: Data(text.utf8)))
        }
        // Anything separated by spaces, new lines, commas or semicolons.
        let words = text
            .components(separatedBy: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: ",;\"'<>")))
            .filter { $0.contains("://") }
        return valid(words)
    }

    /// Feed addresses only, without duplicates (by their normalised form),
    /// in their original order.
    private static func valid(_ candidates: [String]) -> [String] {
        var seen = Set<URL>()
        var result: [String] = []
        for candidate in candidates {
            let trimmed = candidate.trimmingCharacters(in: .whitespacesAndNewlines)
            guard let url = try? FeedURL.normalise(trimmed), seen.insert(url).inserted else { continue }
            result.append(trimmed)
        }
        return result
    }
}

/// Collects `xmlUrl` from every `<outline>`, at any depth.
private final class OPMLReader: NSObject, XMLParserDelegate {
    private var urls: [String] = []

    static func feedURLs(in data: Data) -> [String] {
        let reader = OPMLReader()
        let parser = XMLParser(data: data)
        parser.delegate = reader
        parser.shouldResolveExternalEntities = false
        parser.parse()
        // A truncated file still yields the outlines read before the error.
        return reader.urls
    }

    func parser(
        _ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?,
        qualifiedName: String?, attributes: [String: String] = [:]
    ) {
        guard elementName.lowercased() == "outline" else { return }
        if let url = attributes.first(where: { $0.key.lowercased() == "xmlurl" })?.value {
            urls.append(url)
        }
    }
}
