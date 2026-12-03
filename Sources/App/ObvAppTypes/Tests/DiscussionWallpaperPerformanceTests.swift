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

import XCTest
import CoreGraphics
import ImageIO
@testable import ObvAppTypes


final class DiscussionWallpaperPerformanceTests: XCTestCase {

    func test4KFileDownsamplingRecordsTimeAndMemoryMetrics() throws {
        let sourceURL = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString)
            .appendingPathExtension("jpg")
        defer { try? FileManager.default.removeItem(at: sourceURL) }

        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let context = try XCTUnwrap(CGContext(
            data: nil,
            width: 3840,
            height: 2160,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        let image = try XCTUnwrap(context.makeImage())
        let fixtureData = NSMutableData()
        let destination = try XCTUnwrap(CGImageDestinationCreateWithData(
            fixtureData,
            "public.jpeg" as CFString,
            1,
            nil))
        CGImageDestinationAddImage(destination, image, nil)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
        try (fixtureData as Data).write(to: sourceURL, options: .atomic)

        measure(metrics: [XCTClockMetric(), XCTMemoryMetric()]) {
            let finished = expectation(description: "4K wallpaper thumbnail completed")
            Task {
                let output = await DiscussionWallpaperStore.makeJPEGData(from: sourceURL)
                XCTAssertNotNil(output)
                finished.fulfill()
            }
            wait(for: [finished], timeout: 30)
        }
    }

}
