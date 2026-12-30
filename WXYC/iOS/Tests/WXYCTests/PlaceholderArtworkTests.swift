//
//  PlaceholderArtworkTests.swift
//  WXYC
//
//  Tests the fallback Now Playing artwork, and that the TV target's catalog,
//  which no test bundle hosts, holds the assets it is made from.
//
//  Created by Jake Bromberg on 12/30/26.
//  Copyright © 2026 WXYC. All rights reserved.
//

import Foundation
import Testing
import UIKit
@testable import WXYC

@Suite("Placeholder artwork")
struct PlaceholderArtworkTests {
    /// Located relative to this file: the TV app has no test bundle, so its catalog is read from source.
    private static let tvCatalog = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()  // WXYCTests
        .deletingLastPathComponent()  // Tests
        .deletingLastPathComponent()  // iOS
        .deletingLastPathComponent()  // WXYC
        .appendingPathComponent("WXYC TV/Assets.xcassets")

    private static func swatch(_ side: CGFloat, _ color: UIColor) -> UIImage {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        return UIGraphicsImageRenderer(size: CGSize(width: side, height: side), format: format).image {
            color.setFill()
            $0.fill(CGRect(x: 0, y: 0, width: side, height: side))
        }
    }

    @Test(
        "The TV catalog has each asset under the exact name it is loaded by",
        arguments: [PlaceholderArtwork.backgroundName, PlaceholderArtwork.logoName]
    )
    func tvCatalogHasAsset(name: String) throws {
        // The directory listing is compared, not a path looked up: the file system ignores case, while
        // an asset catalog does not.
        let entries = try FileManager.default.contentsOfDirectory(atPath: Self.tvCatalog.path)
        #expect(entries.contains("\(name).imageset"))
    }

    @Test("Both assets load on this platform")
    func assetsLoad() {
        #expect(UIImage(named: PlaceholderArtwork.backgroundName) != nil)
        #expect(UIImage(named: PlaceholderArtwork.logoName) != nil)
        #expect(PlaceholderArtwork.image.cgImage != nil)
    }

    @Test("A narrow background is enlarged to the minimum width, a wide one is left alone", arguments: [
        (minimumWidth: CGFloat(0), expected: 57),
        (minimumWidth: 40, expected: 57),
        (minimumWidth: 430, expected: 430),
    ])
    func compositeWidth(minimumWidth: CGFloat, expected: Int) {
        let image = PlaceholderArtwork.composite(
            background: Self.swatch(57, .blue),
            logo: Self.swatch(200, .white),
            minimumWidth: minimumWidth
        )

        #expect(image.cgImage?.width == expected)
        #expect(image.cgImage?.height == expected)
    }

    @Test("A missing asset leaves out its layer instead of crashing")
    func missingAssets() {
        let background = Self.swatch(57, .blue)
        let logo = Self.swatch(200, .white)

        #expect(PlaceholderArtwork.composite(background: background, logo: nil, minimumWidth: 0).cgImage?.width == 57)
        #expect(PlaceholderArtwork.composite(background: nil, logo: logo, minimumWidth: 0).cgImage?.width == 200)
        #expect(PlaceholderArtwork.composite(background: nil, logo: nil, minimumWidth: 0).cgImage == nil)
    }
}
