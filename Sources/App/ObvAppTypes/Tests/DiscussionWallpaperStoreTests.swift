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
import CoreGraphics
import ImageIO
import Testing
@testable import ObvAppTypes
import ObvTypes
import ObvCrypto


@Suite(.serialized)
struct DiscussionWallpaperStoreTests {

    private static func makeCryptoIds() throws -> [ObvCryptoId] {
        let identityURLs = try [
            #require(URL(string: "https://invitation.olvid.io/#AwAAAIAAAAAAXmh0dHBzOi8vc2VydmVyLmRldi5vbHZpZC5pbwAA1-NJhAuO742VYzS5WXQnM3ACnlxX_ZTYt9BUHrotU2UBA_FlTxBTrcgXN9keqcV4-LOViz3UtdEmTZppHANX3JYAAAAAGEFsaWNlIFdvcmsgKENFTyBAIE9sdmlkKQ==")),
            #require(URL(string: "https://invitation.olvid.io/#AwAAAHAAAAAAXmh0dHBzOi8vc2VydmVyLmRldi5vbHZpZC5pbwAAVZx8aqikpCe4h3ayCwgKBf-2nDwz-a6vxUo3-ep5azkBUjimUf3J--GXI8WTc2NIysQbw5fxmsY9TpjnDsZMW-AAAAAACEJvYiBXb3Jr")),
        ]
        return try identityURLs.map { url in
            try #require(ObvURLIdentity(urlRepresentation: url)).cryptoId
        }
    }

    private static func makeJPEGData(width: Int = 16, height: Int = 16) throws -> Data {
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let context = try #require(CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        let image = try #require(context.makeImage())
        let output = NSMutableData()
        let destination = try #require(CGImageDestinationCreateWithData(
            output,
            "public.jpeg" as CFString,
            1,
            nil))
        CGImageDestinationAddImage(destination, image, nil)
        #expect(CGImageDestinationFinalize(destination))
        return output as Data
    }

    @Test
    func wallpapersAreIsolatedPersistedAndRemovedPerDiscussion() async throws {
        let cryptoIds = try Self.makeCryptoIds()
        let ownedCryptoId = cryptoIds[0]
        let contactCryptoId = cryptoIds[1]

        let oneToOne = ObvDiscussionIdentifier.oneToOne(
            id: ObvContactIdentifier(contactCryptoId: contactCryptoId, ownedCryptoId: ownedCryptoId))
        let groupV1 = ObvDiscussionIdentifier.groupV1(
            id: ObvGroupV1Identifier(
                ownedCryptoId: ownedCryptoId,
                groupV1Identifier: GroupV1Identifier(groupUid: .zero, groupOwner: contactCryptoId)))

        try? await DiscussionWallpaperStore.remove(for: oneToOne)
        try? await DiscussionWallpaperStore.remove(for: groupV1)

        let firstImage = try Self.makeJPEGData(width: 16, height: 16)
        let secondImage = try Self.makeJPEGData(width: 24, height: 18)

        try await DiscussionWallpaperStore.save(firstImage, for: oneToOne)
        try await DiscussionWallpaperStore.save(secondImage, for: groupV1)

        let loadedOneToOne = await DiscussionWallpaperStore.loadData(for: oneToOne)
        let loadedGroup = await DiscussionWallpaperStore.loadData(for: groupV1)
        #expect(loadedOneToOne == firstImage)
        #expect(loadedGroup == secondImage)

        let applicationSupport = try #require(FileManager.default.urls(
            for: .applicationSupportDirectory,
            in: .userDomainMask).first)
        let wallpaperDirectory = applicationSupport.appendingPathComponent(
            "DiscussionWallpapers",
            isDirectory: true)
        let directoryValues = try wallpaperDirectory.resourceValues(forKeys: [.isExcludedFromBackupKey])
        #expect(directoryValues.isExcludedFromBackup == true)

        // Read the file independently of the store actor to verify that the value is
        // genuinely persisted on disk rather than merely cached by the store.
        let identifierDigest = SHA256.hash(data: Data(oneToOne.description.utf8))
        let filename = identifierDigest.map { String(format: "%02x", Int($0)) }.joined() + ".jpg"
        let persistedFileURL = wallpaperDirectory.appendingPathComponent(filename)
        #expect(try Data(contentsOf: persistedFileURL) == firstImage)

        try await DiscussionWallpaperStore.remove(for: oneToOne)
        let removedOneToOne = await DiscussionWallpaperStore.loadData(for: oneToOne)
        let retainedGroup = await DiscussionWallpaperStore.loadData(for: groupV1)
        #expect(removedOneToOne == nil)
        #expect(retainedGroup == secondImage)
        #expect(FileManager.default.fileExists(atPath: persistedFileURL.path) == false)
        try await DiscussionWallpaperStore.remove(for: groupV1)
    }

    @Test
    func storeRejectsCorruptAndOversizedWallpaperData() async throws {
        let cryptoIds = try Self.makeCryptoIds()
        let discussion = ObvDiscussionIdentifier.oneToOne(
            id: ObvContactIdentifier(contactCryptoId: cryptoIds[1], ownedCryptoId: cryptoIds[0]))
        try await DiscussionWallpaperStore.remove(for: discussion)

        do {
            try await DiscussionWallpaperStore.save(Data([0xFF, 0xD8, 0xFF, 0x01]), for: discussion)
            Issue.record("The store accepted an invalid JPEG")
        } catch {
            // Invalid input must be rejected before any file is written.
        }
        #expect(await DiscussionWallpaperStore.loadData(for: discussion) == nil)

        do {
            try await DiscussionWallpaperStore.save(Data(repeating: 0, count: 12 * 1024 * 1024 + 1), for: discussion)
            Issue.record("The store accepted an oversized wallpaper")
        } catch {
            // The file-size limit is enforced before ImageIO decodes the input.
        }
        #expect(await DiscussionWallpaperStore.loadData(for: discussion) == nil)

        let fullResolutionImage = try Self.makeJPEGData(width: 3840, height: 2160)
        do {
            try await DiscussionWallpaperStore.save(fullResolutionImage, for: discussion)
            Issue.record("The store accepted an image larger than the normalized pixel limit")
        } catch {
            // Full-resolution originals must pass through the downsampling pipeline.
        }
        #expect(await DiscussionWallpaperStore.loadData(for: discussion) == nil)
    }

    @Test
    func storeEnforcesGlobalStorageLimit() async throws {
        let cryptoIds = try Self.makeCryptoIds()
        let discussion = ObvDiscussionIdentifier.oneToOne(
            id: ObvContactIdentifier(contactCryptoId: cryptoIds[1], ownedCryptoId: cryptoIds[0]))
        try await DiscussionWallpaperStore.remove(for: discussion)

        let applicationSupport = try #require(FileManager.default.urls(
            for: .applicationSupportDirectory,
            in: .userDomainMask).first)
        let wallpaperDirectory = applicationSupport.appendingPathComponent(
            "DiscussionWallpapers",
            isDirectory: true)
        try FileManager.default.createDirectory(
            at: wallpaperDirectory,
            withIntermediateDirectories: true)
        let quotaFixtureURL = wallpaperDirectory.appendingPathComponent("quota-fixture-\\(UUID().uuidString).jpg")
        #expect(FileManager.default.createFile(atPath: quotaFixtureURL.path, contents: Data()))
        defer { try? FileManager.default.removeItem(at: quotaFixtureURL) }
        let quotaFixtureHandle = try FileHandle(forWritingTo: quotaFixtureURL)
        try quotaFixtureHandle.truncate(atOffset: 200 * 1024 * 1024)
        try quotaFixtureHandle.close()

        do {
            try await DiscussionWallpaperStore.save(try Self.makeJPEGData(), for: discussion)
            Issue.record("The store accepted another wallpaper after reaching its global storage limit")
        } catch DiscussionWallpaperStore.StoreError.storageLimitExceeded {
            // Existing wallpapers are preserved; the new one is rejected.
        }
        #expect(await DiscussionWallpaperStore.loadData(for: discussion) == nil)
    }

    @Test
    func largeImagesAreDownsampledToTheMaximumPixelSize() async throws {
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        guard let context = CGContext(
                data: nil,
                width: 3840,
                height: 2160,
                bitsPerComponent: 8,
                bytesPerRow: 0,
                space: colorSpace,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
              let image = context.makeImage() else {
            Issue.record("Could not create the large-image test fixture")
            return
        }

        let input = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(input, "public.jpeg" as CFString, 1, nil) else {
            Issue.record("Could not create the JPEG test fixture")
            return
        }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else {
            Issue.record("Could not encode the JPEG test fixture")
            return
        }

        let sourceURL = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString)
            .appendingPathExtension("jpg")
        try (input as Data).write(to: sourceURL, options: .atomic)
        defer { try? FileManager.default.removeItem(at: sourceURL) }

        guard let output = await DiscussionWallpaperStore.makeJPEGData(from: sourceURL) else {
            Issue.record("The URL-based image processor rejected a valid JPEG")
            return
        }
        guard let source = CGImageSourceCreateWithData(output as CFData, nil),
              let processedImage = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
            Issue.record("The processed JPEG could not be decoded")
            return
        }

        #expect(processedImage.width <= 2048)
        #expect(processedImage.height <= 2048)
        #expect(processedImage.width == 2048)
        #expect(processedImage.height == 1152)
    }

    @Test
    func removingAnAlreadyRemovedWallpaperIsSafe() async throws {
        let cryptoIds = try Self.makeCryptoIds()
        let ownedCryptoId = cryptoIds[0]
        let contactCryptoId = cryptoIds[1]
        let discussion = ObvDiscussionIdentifier.oneToOne(
            id: ObvContactIdentifier(contactCryptoId: contactCryptoId, ownedCryptoId: ownedCryptoId))

        try await DiscussionWallpaperStore.remove(for: discussion)
        #expect(await DiscussionWallpaperStore.loadData(for: discussion) == nil)
        try await DiscussionWallpaperStore.remove(for: discussion)
        #expect(await DiscussionWallpaperStore.loadData(for: discussion) == nil)
    }

    @Test
    func imageProcessorHonorsCancellationBeforeStarting() async {
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        guard let context = CGContext(
                data: nil,
                width: 2,
                height: 2,
                bitsPerComponent: 8,
                bytesPerRow: 0,
                space: colorSpace,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
              let image = context.makeImage() else {
            Issue.record("Could not create the cancellation test image")
            return
        }

        let input = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(input, "public.jpeg" as CFString, 1, nil) else {
            Issue.record("Could not create the cancellation test JPEG")
            return
        }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else {
            Issue.record("Could not encode the cancellation test JPEG")
            return
        }

        let task = Task {
            withUnsafeCurrentTask { currentTask in
                currentTask?.cancel()
            }
            return await DiscussionWallpaperStore.makeJPEGData(from: input as Data)
        }
        #expect(await task.value == nil)
    }

    @Test
    func imageProcessorPropagatesCancellationAfterWorkerStarts() async throws {
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        guard let context = CGContext(
                data: nil,
                width: 3840,
                height: 2160,
                bitsPerComponent: 8,
                bytesPerRow: 0,
                space: colorSpace,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
              let image = context.makeImage() else {
            Issue.record("Could not create the in-flight cancellation fixture")
            return
        }

        let input = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(input, "public.jpeg" as CFString, 1, nil) else {
            Issue.record("Could not create the in-flight cancellation JPEG")
            return
        }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else {
            Issue.record("Could not encode the in-flight cancellation JPEG")
            return
        }

        let sourceURL = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString)
            .appendingPathExtension("jpg")
        try (input as Data).write(to: sourceURL, options: .atomic)
        defer { try? FileManager.default.removeItem(at: sourceURL) }

        let workerStarted = AsyncStream<Void>.makeStream()
        let allowWorkerToContinue = AsyncStream<Void>.makeStream()
        let task = Task {
            await DiscussionWallpaperStore.makeJPEGData(from: sourceURL) {
                workerStarted.continuation.yield(())
                var iterator = allowWorkerToContinue.stream.makeAsyncIterator()
                _ = await iterator.next()
            }
        }

        var workerStartIterator = workerStarted.stream.makeAsyncIterator()
        guard await workerStartIterator.next() != nil else {
            task.cancel()
            allowWorkerToContinue.continuation.yield(())
            workerStarted.continuation.finish()
            allowWorkerToContinue.continuation.finish()
            Issue.record("The image-processing worker did not start")
            _ = await task.value
            return
        }

        task.cancel()
        allowWorkerToContinue.continuation.yield(())
        workerStarted.continuation.finish()
        allowWorkerToContinue.continuation.finish()
        #expect(await task.value == nil)
    }

    @Test
    func imageProcessorRejectsInvalidData() async {
        let result = await DiscussionWallpaperStore.makeJPEGData(from: Data([0x00, 0x01, 0x02]))
        #expect(result == nil)
    }

}
