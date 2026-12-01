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
import CryptoKit

public enum DiscussionWallpaperStore {

    private static let directoryName = "DiscussionWallpapers"
    public static let didChangeNotification = Notification.Name("io.olvid.discussionWallpaperDidChange")
    public static let discussionIdentifierUserInfoKey = "discussionIdentifier"

    public static func loadData(for discussionIdentifier: ObvDiscussionIdentifier) -> Data? {
        try? Data(contentsOf: fileURL(for: discussionIdentifier))
    }

    public static func save(_ data: Data, for discussionIdentifier: ObvDiscussionIdentifier) throws {
        let fileManager = FileManager.default
        let directoryURL = wallpaperDirectoryURL()
        try fileManager.createDirectory(
            at: directoryURL,
            withIntermediateDirectories: true)

        // Exclude the whole directory before writing the image. This makes the
        // local-only guarantee explicit and avoids silently backing up a wallpaper
        // if setting the resource value on an individual file fails.
        var resourceValues = URLResourceValues()
        resourceValues.isExcludedFromBackup = true
        var mutableDirectoryURL = directoryURL
        try mutableDirectoryURL.setResourceValues(resourceValues)

        try data.write(to: fileURL(for: discussionIdentifier), options: .atomic)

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

    private static func wallpaperDirectoryURL() -> URL {
        let applicationSupportDirectory = FileManager.default.urls(
            for: .applicationSupportDirectory,
            in: .userDomainMask)[0]
        return applicationSupportDirectory.appendingPathComponent(directoryName, isDirectory: true)
    }

    private static func fileURL(for discussionIdentifier: ObvDiscussionIdentifier) -> URL {
        // The lossless description can be longer than the filesystem's per-component
        // filename limit. Hash it to retain a stable, collision-resistant per-chat key.
        let identifierData = Data(discussionIdentifier.description.utf8)
        let digest = SHA256.hash(data: identifierData)
        let filename = digest.map { String(format: "%02x", Int($0)) }.joined() + ".jpg"
        return wallpaperDirectoryURL().appendingPathComponent(filename, isDirectory: false)
    }
}
