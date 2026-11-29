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

public enum DiscussionWallpaperStore {

    private static let directoryName = "DiscussionWallpapers"
    public static let didChangeNotification = Notification.Name("io.olvid.discussionWallpaperDidChange")
    public static let discussionIdentifierUserInfoKey = "discussionIdentifier"

    public static func loadData(for discussionIdentifier: ObvDiscussionIdentifier) -> Data? {
        try? Data(contentsOf: fileURL(for: discussionIdentifier))
    }

    public static func save(_ data: Data, for discussionIdentifier: ObvDiscussionIdentifier) throws {
        let fileManager = FileManager.default
        let url = fileURL(for: discussionIdentifier)
        try fileManager.createDirectory(
            at: url.deletingLastPathComponent(),
            withIntermediateDirectories: true)
        try data.write(to: url, options: .atomic)

        var resourceValues = URLResourceValues()
        resourceValues.isExcludedFromBackup = true
        var mutableURL = url
        try? mutableURL.setResourceValues(resourceValues)

        NotificationCenter.default.post(
            name: didChangeNotification,
            object: nil,
            userInfo: [discussionIdentifierUserInfoKey: discussionIdentifier.description])
    }

    public static func remove(for discussionIdentifier: ObvDiscussionIdentifier) throws {
        let url = fileURL(for: discussionIdentifier)
        if FileManager.default.fileExists(atPath: url.path) {
            try FileManager.default.removeItem(at: url)
        }
        NotificationCenter.default.post(
            name: didChangeNotification,
            object: nil,
            userInfo: [discussionIdentifierUserInfoKey: discussionIdentifier.description])
    }

    private static func fileURL(for discussionIdentifier: ObvDiscussionIdentifier) -> URL {
        let applicationSupportDirectory = FileManager.default.urls(
            for: .applicationSupportDirectory,
            in: .userDomainMask)[0]
        return applicationSupportDirectory
            .appendingPathComponent(directoryName, isDirectory: true)
            .appendingPathComponent("\(discussionIdentifier.description).jpg", isDirectory: false)
    }
}
