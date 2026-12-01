/*
 *  Olvid for iOS
 *  Copyright © 2019-2026 Olvid SAS
 *
 *  This file is part of Olvid for iOS.
 *
 *  Olvid is free software: you can redistribute it and/or modify
 *  it under the terms of the GNU Affero General Public License, version 3,
 *  as published by the Free Software Foundation.
 *
 *  Olvid is distributed in the hope that it will be useful,
 *  but WITHOUT ANY WARRANTY; without even the implied warranty of
 *  MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
 *  GNU Affero General Public License for more details.
 *
 *  You should have received a copy of the GNU Affero General Public License
 *  along with Olvid.  If not, see <https://www.gnu.org/licenses/>.
 */

import Foundation
import Testing
import ObvAppTypes
import ObvTypes
import ObvCrypto

struct DiscussionWallpaperStoreTests {

    private static let identitiesAsURLs: [URL] = [
        URL(string: "https://invitation.olvid.io/#AwAAAIAAAAAAXmh0dHBzOi8vc2VydmVyLmRldi5vbHZpZC5pbwAA1-NJhAuO742VYzS5WXQnM3ACnlxX_ZTYt9BUHrotU2UBA_FlTxBTrcgXN9keqcV4-LOViz3UtdEmTZppHANX3JYAAAAAGEFsaWNlIFdvcmsgKENFTyBAIE9sdmlkKQ==")!,
        URL(string: "https://invitation.olvid.io/#AwAAAHAAAAAAXmh0dHBzOi8vc2VydmVyLmRldi5vbHZpZC5pbwAAVZx8aqikpCe4h3ayCwgKBf-2nDwz-a6vxUo3-ep5azkBUjimUf3J--GXI8WTc2NIysQbw5fxmsY9TpjnDsZMW-AAAAAACEJvYiBXb3Jr")!,
    ]

    private static let cryptoIds = identitiesAsURLs.map { ObvURLIdentity(urlRepresentation: $0)!.cryptoId }

    @Test func wallpapersAreIsolatedPersistedAndRemovedPerDiscussion() throws {
        let ownedCryptoId = Self.cryptoIds[0]
        let contactCryptoId = Self.cryptoIds[1]

        let oneToOne = ObvDiscussionIdentifier.oneToOne(
            id: ObvContactIdentifier(contactCryptoId: contactCryptoId, ownedCryptoId: ownedCryptoId))
        let groupV1 = ObvDiscussionIdentifier.groupV1(
            id: ObvGroupV1Identifier(
                ownedCryptoId: ownedCryptoId,
                groupV1Identifier: GroupV1Identifier(groupUid: .zero, groupOwner: contactCryptoId)))

        // Ensure the test does not inherit data from a previous interrupted run.
        try? DiscussionWallpaperStore.remove(for: oneToOne)
        try? DiscussionWallpaperStore.remove(for: groupV1)
        defer {
            try? DiscussionWallpaperStore.remove(for: oneToOne)
            try? DiscussionWallpaperStore.remove(for: groupV1)
        }

        let firstImage = Data([0xFF, 0xD8, 0xFF, 0x01])
        let secondImage = Data([0xFF, 0xD8, 0xFF, 0x02])

        try DiscussionWallpaperStore.save(firstImage, for: oneToOne)
        try DiscussionWallpaperStore.save(secondImage, for: groupV1)

        #expect(DiscussionWallpaperStore.loadData(for: oneToOne) == firstImage)
        #expect(DiscussionWallpaperStore.loadData(for: groupV1) == secondImage)

        let applicationSupport = try #require(FileManager.default.urls(
            for: .applicationSupportDirectory,
            in: .userDomainMask).first)
        let wallpaperDirectory = applicationSupport.appendingPathComponent(
            "DiscussionWallpapers",
            isDirectory: true)
        let directoryValues = try wallpaperDirectory.resourceValues(forKeys: [.isExcludedFromBackupKey])
        #expect(directoryValues.isExcludedFromBackup == true)

        try DiscussionWallpaperStore.remove(for: oneToOne)
        #expect(DiscussionWallpaperStore.loadData(for: oneToOne) == nil)
        #expect(DiscussionWallpaperStore.loadData(for: groupV1) == secondImage)
    }
}
