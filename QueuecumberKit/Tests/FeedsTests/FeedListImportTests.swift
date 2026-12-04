// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
import Testing
@testable import Feeds

struct FeedListImportTests {
    @Test func readsNestedOPMLOutlines() {
        let opml = """
        <?xml version="1.0" encoding="UTF-8"?>
        <opml version="2.0">
          <head><title>Subscriptions</title></head>
          <body>
            <outline text="Feeds">
              <outline type="rss" text="Pickled" xmlUrl="https://example.com/pickled.xml"/>
              <outline type="rss" text="Brine &amp; Co" xmlURL="http://example.org/brine"/>
            </outline>
            <outline type="rss" text="Again" xmlUrl="https://EXAMPLE.com/pickled.xml"/>
            <outline text="No feed here"/>
          </body>
        </opml>
        """
        #expect(FeedListImport.addresses(in: Data(opml.utf8)) == [
            "https://example.com/pickled.xml",
            "http://example.org/brine",
        ])
    }

    @Test func readsAPastedList() {
        let text = """
        https://example.com/a.xml
          feed://example.com/b.rss,https://user:secret@private.example.com/feed?token=x
        not a url
        https://example.com/a.xml
        mailto://nope
        """
        #expect(FeedListImport.addresses(in: text) == [
            "https://example.com/a.xml",
            "feed://example.com/b.rss",
            "https://user:secret@private.example.com/feed?token=x",
        ])
    }

    @Test func emptyAndJunkGiveNothing() {
        #expect(FeedListImport.addresses(in: "").isEmpty)
        #expect(FeedListImport.addresses(in: "hello world").isEmpty)
        #expect(FeedListImport.addresses(in: "<opml><body><outline").isEmpty)
    }

    @Test func readsOPMLInItsOwnEncoding() throws {
        let latin1 = """
        <?xml version="1.0" encoding="ISO-8859-1"?>
        <opml version="1.0"><body>
          <outline text="Café Æblegrød" xmlUrl="https://example.com/cafe.xml"/>
          <outline text="Øl" xmlUrl="https://example.com/ol.xml"/>
        </body></opml>
        """
        let latin1Data = try #require(latin1.data(using: .isoLatin1))
        #expect(FeedListImport.addresses(in: latin1Data) == ["https://example.com/cafe.xml", "https://example.com/ol.xml"])

        let utf16 = latin1.replacingOccurrences(of: "ISO-8859-1", with: "UTF-16")
        let utf16Data = try #require(utf16.data(using: .utf16)) // with a byte order mark
        #expect(FeedListImport.addresses(in: utf16Data) == ["https://example.com/cafe.xml", "https://example.com/ol.xml"])
    }
}
