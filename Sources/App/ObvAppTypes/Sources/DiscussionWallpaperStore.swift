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
import ImageIO
import UIKit
import ObvTypes

private let maximumWallpaperPixelSize = 2048
private let maximumWallpaperFileSize = 12 * 1024 * 1024
private let maximumWallpaperStorageBytes = 200 * 1024 * 1024

private enum WallpaperFileAccessError: Error {
    case storageLimitExceeded
}

/// Accept only the normalized JPEGs produced by the image pipeline. This keeps the
/// on-disk format truthful, rejects corrupt input, and bounds both decoded dimensions
/// and stored bytes even if another caller uses the store directly.
private func isValidWallpaperJPEG(_ data: Data) -> Bool {
    guard !data.isEmpty,
          data.count <= maximumWallpaperFileSize,
          let source = CGImageSourceCreateWithData(data as CFData, nil),
          let sourceType = CGImageSourceGetType(source),
          CFEqual(sourceType, "public.jpeg" as CFString),
          CGImageSourceGetCount(source) > 0,
          let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
          let width = properties[kCGImagePropertyPixelWidth] as? Int,
          let height = properties[kCGImagePropertyPixelHeight] as? Int,
          width > 0,
          height > 0,
          width <= maximumWallpaperPixelSize,
          height <= maximumWallpaperPixelSize else {
        return false
    }

    let thumbnailOptions: [CFString: Any] = [
        kCGImageSourceCreateThumbnailFromImageAlways: true,
        kCGImageSourceThumbnailMaxPixelSize: maximumWallpaperPixelSize,
        kCGImageSourceShouldCacheImmediately: true,
    ]
    return CGImageSourceCreateThumbnailAtIndex(source, 0, thumbnailOptions as CFDictionary) != nil
}


private actor DiscussionWallpaperFileAccess {

    func loadData(at fileURL: URL) -> Data? {
        try? Data(contentsOf: fileURL, options: [.mappedIfSafe])
    }

    func save(_ data: Data, to fileURL: URL, in directoryURL: URL) throws {
        let fileManager = FileManager.default
        try fileManager.createDirectory(
            at: directoryURL,
            withIntermediateDirectories: true)

        let existingFiles = try fileManager.contentsOfDirectory(
            at: directoryURL,
            includingPropertiesForKeys: [.fileSizeKey],
            options: [.skipsHiddenFiles])
        var existingWallpaperBytes = 0
        for existingURL in existingFiles where existingURL != fileURL && existingURL.pathExtension.lowercased() == "jpg" {
            let values = try existingURL.resourceValues(forKeys: [.fileSizeKey])
            existingWallpaperBytes += values.fileSize ?? 0
        }
        guard existingWallpaperBytes <= maximumWallpaperStorageBytes,
              data.count <= maximumWallpaperStorageBytes - existingWallpaperBytes else {
            throw WallpaperFileAccessError.storageLimitExceeded
        }

        // Exclude the whole directory before writing the image. This makes the
        // local-only guarantee explicit and avoids silently backing up a wallpaper
        // if setting the resource value on an individual file fails.
        var resourceValues = URLResourceValues()
        resourceValues.isExcludedFromBackup = true
        var mutableDirectoryURL = directoryURL
        try mutableDirectoryURL.setResourceValues(resourceValues)

        // Wallpapers can contain sensitive personal photos. Protect the file at rest
        // and make it unavailable while the device is locked.
        try data.write(to: fileURL, options: [.atomic, .completeFileProtection])
    }

    @discardableResult
    func remove(at fileURL: URL) throws -> Bool {
        guard FileManager.default.fileExists(atPath: fileURL.path) else { return false }
        try FileManager.default.removeItem(at: fileURL)
        return true
    }

}


// CGImage is immutable. The wrapper allows the decoded image to cross back from
// the worker task without moving image decoding onto the main actor.
private struct SendableWallpaperCGImage: @unchecked Sendable {
    let image: CGImage
}


public enum DiscussionWallpaperStore {

    private static let directoryName = "DiscussionWallpapers"
    private static let maximumPixelSize = maximumWallpaperPixelSize
    private static let fileAccess = DiscussionWallpaperFileAccess()

    public static let didChangeNotification = Notification.Name("io.olvid.discussionWallpaperDidChange")
    public static let discussionIdentifierUserInfoKey = "discussionIdentifier"

    public enum StoreError: Error {
        case applicationSupportDirectoryUnavailable
        case invalidImageData
        case storageLimitExceeded
    }

    private enum ImageSource: Sendable {
        case data(Data)
        case url(URL)
    }

    public static func loadData(for discussionIdentifier: ObvDiscussionIdentifier) async -> Data? {
        guard let directoryURL = wallpaperDirectoryURL() else { return nil }
        let url = fileURL(for: discussionIdentifier, in: directoryURL)
        return await fileAccess.loadData(at: url)
    }

    @MainActor
    public static func loadImage(for discussionIdentifier: ObvDiscussionIdentifier) async -> UIImage? {
        guard let data = await loadData(for: discussionIdentifier),
              !Task.isCancelled else {
            return nil
        }
        return await makeUIImage(from: data)
    }

    public static func save(_ data: Data, for discussionIdentifier: ObvDiscussionIdentifier) async throws {
        guard isValidWallpaperJPEG(data) else {
            throw StoreError.invalidImageData
        }
        guard let directoryURL = wallpaperDirectoryURL() else {
            throw StoreError.applicationSupportDirectoryUnavailable
        }

        let url = fileURL(for: discussionIdentifier, in: directoryURL)
        let identifierDescription = discussionIdentifier.description
        do {
            try await fileAccess.save(data, to: url, in: directoryURL)
        } catch WallpaperFileAccessError.storageLimitExceeded {
            throw StoreError.storageLimitExceeded
        }
        await postDidChange(for: identifierDescription)
    }

    public static func remove(for discussionIdentifier: ObvDiscussionIdentifier) async throws {
        guard let directoryURL = wallpaperDirectoryURL() else {
            throw StoreError.applicationSupportDirectoryUnavailable
        }

        let url = fileURL(for: discussionIdentifier, in: directoryURL)
        let identifierDescription = discussionIdentifier.description
        var lastError: Error?

        // Filesystem deletion can fail transiently (for example while another system
        // operation is touching the file). Retry before reporting a failed cleanup.
        for attempt in 0..<3 {
            do {
                let didRemoveFile = try await fileAccess.remove(at: url)
                if didRemoveFile {
                    await postDidChange(for: identifierDescription)
                }
                return
            } catch {
                lastError = error
                guard attempt < 2 else { break }
                try await Task.sleep(nanoseconds: UInt64(attempt + 1) * 150_000_000)
            }
        }

        if let lastError {
            throw lastError
        }
    }

    /// Downsamples and normalizes a selected image without doing ImageIO or JPEG
    /// encoding work on the caller's executor.
    public static func makeJPEGData(from data: Data) async -> Data? {
        await makeJPEGData(from: .data(data), processingDidStart: nil)
    }

    /// Processes a picker-provided file URL without first materializing the full original
    /// image in memory. ImageIO creates only the downsampled thumbnail.
    public static func makeJPEGData(from url: URL) async -> Data? {
        await makeJPEGData(from: .url(url), processingDidStart: nil)
    }

    // Internal overload used to deterministically verify cancellation after the detached
    // worker has started. Production callers use the public URL overload above.
    static func makeJPEGData(
        from url: URL,
        processingDidStart: @escaping @Sendable () async -> Void
    ) async -> Data? {
        await makeJPEGData(from: .url(url), processingDidStart: processingDidStart)
    }

    private static func makeJPEGData(
        from input: ImageSource,
        processingDidStart: (@Sendable () async -> Void)?
    ) async -> Data? {
        guard !Task.isCancelled else { return nil }

        let processingTask = Task.detached(priority: .userInitiated) { () -> Data? in
            await processingDidStart?()
            guard !Task.isCancelled else { return nil }

            let source: CGImageSource?
            switch input {
            case .data(let data):
                source = CGImageSourceCreateWithData(data as CFData, nil)
            case .url(let url):
                source = CGImageSourceCreateWithURL(url as CFURL, nil)
            }

            guard !Task.isCancelled, let source else {
                return nil
            }

            let options: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: maximumPixelSize,
                kCGImageSourceShouldCacheImmediately: true,
            ]

            guard let thumbnail = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary),
                  !Task.isCancelled else {
                return nil
            }

            let output = NSMutableData()
            guard let destination = CGImageDestinationCreateWithData(
                output,
                "public.jpeg" as CFString,
                1,
                nil) else {
                return nil
            }

            CGImageDestinationAddImage(
                destination,
                thumbnail,
                [kCGImageDestinationLossyCompressionQuality: 0.82] as CFDictionary)

            guard CGImageDestinationFinalize(destination), !Task.isCancelled else {
                return nil
            }

            return output as Data
        }

        return await withTaskCancellationHandler {
            await processingTask.value
        } onCancel: {
            processingTask.cancel()
        }
    }

    /// Decodes the already-downsampled wallpaper off the main actor. Only the
    /// lightweight UIImage wrapper is created after the decoded CGImage returns.
    @MainActor
    public static func makeUIImage(from data: Data) async -> UIImage? {
        let decodingTask = Task.detached(priority: .userInitiated) { () -> SendableWallpaperCGImage? in
            guard !Task.isCancelled,
                  let source = CGImageSourceCreateWithData(data as CFData, nil) else {
                return nil
            }

            let options: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: maximumPixelSize,
                kCGImageSourceShouldCacheImmediately: true,
            ]

            guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary),
                  !Task.isCancelled else {
                return nil
            }

            return SendableWallpaperCGImage(image: image)
        }

        let decodedImage = await withTaskCancellationHandler {
            await decodingTask.value
        } onCancel: {
            decodingTask.cancel()
        }

        guard !Task.isCancelled else { return nil }
        return decodedImage.map { UIImage(cgImage: $0.image) }
    }

    private static func postDidChange(for identifierDescription: String) async {
        await MainActor.run {
            NotificationCenter.default.post(
                name: didChangeNotification,
                object: nil,
                userInfo: [discussionIdentifierUserInfoKey: identifierDescription])
        }
    }

    private static func wallpaperDirectoryURL() -> URL? {
        FileManager.default.urls(
            for: .applicationSupportDirectory,
            in: .userDomainMask)
            .first?
            .appendingPathComponent(directoryName, isDirectory: true)
    }

    private static func fileURL(
        for discussionIdentifier: ObvDiscussionIdentifier,
        in directoryURL: URL
    ) -> URL {
        // The lossless description can be longer than the filesystem's per-component
        // filename limit. Hash it to retain a stable, collision-resistant per-chat key.
        let identifierData = Data(discussionIdentifier.description.utf8)
        let digest = SHA256.hash(data: identifierData)
        let filename = digest.map { String(format: "%02x", Int($0)) }.joined() + ".jpg"
        return directoryURL.appendingPathComponent(filename, isDirectory: false)
    }

}
