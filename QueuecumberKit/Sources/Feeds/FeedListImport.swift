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
        if let text = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1) {
            return addresses(in: text)
        }
        return []
    }

    public static func addresses(in text: String) -> [String] {
        let candidates: [String]
        if text.range(of: "<opml", options: .caseInsensitive) != nil {
            candidates = OPMLReader.feedURLs(in: Data(text.utf8))
        } else {
            // Anything separated by spaces, new lines, commas or semicolons.
            candidates = text
                .components(separatedBy: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: ",;\"'<>")))
                .filter { $0.contains("://") }
        }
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
