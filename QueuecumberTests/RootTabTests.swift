// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Testing
@testable import Queuecumber

struct RootTabTests {
    @Test func tabsAppearInExpectedOrder() {
        #expect(RootTab.allCases == [.upNext, .latest, .library])
    }

    @Test func everyTabHasAnIcon() {
        for tab in RootTab.allCases {
            #expect(!tab.systemImage.isEmpty)
        }
    }
}
