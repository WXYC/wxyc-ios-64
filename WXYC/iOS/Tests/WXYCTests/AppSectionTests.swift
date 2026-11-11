//
//  AppSectionTests.swift
//  WXYC
//
//  Verifies the top-level `AppSection` metadata. As of the liked-songs feature
//  (#492) there are four sections — Now Playing, On Tour, Liked, Station — each
//  carrying the SF Symbols the app already speaks on adjacent surfaces: radio in
//  the widget and Siri intent, ticket in the Box Office ticket language, heart in
//  the playcut like affordance, and the antenna for the station page (the Info
//  junk drawer regrouped; see docs/ideas/info-tab-junk-drawer.html).
//
//  Created by Jake Bromberg on 07/13/26.
//  Copyright © 2026 WXYC. All rights reserved.
//

import SwiftUI
import Testing
import Wallpaper
@testable import WXYC

@Suite("AppSection")
struct AppSectionTests {
    @Test("Four sections in order: Now Playing, On Tour, Liked, Station")
    func caseOrder() {
        #expect(AppSection.allCases == [.playlist, .onTour, .liked, .station])
    }

    @Test("The Now Playing section is labeled for the live stream")
    func nowPlayingMetadata() {
        #expect(AppSection.playlist.title == "Now Playing")
        #expect(AppSection.playlist.systemImage == "radio")
    }

    @Test("The On Tour section is labeled with the ticket glyph")
    func onTourMetadata() {
        #expect(AppSection.onTour.title == "On Tour")
        #expect(AppSection.onTour.systemImage == "ticket")
    }

    @Test("The Liked section is labeled with the heart glyph")
    func likedMetadata() {
        #expect(AppSection.liked.title == "Liked")
        #expect(AppSection.liked.systemImage == "heart")
    }

    @Test("The Station section is labeled with the antenna glyph")
    func stationMetadata() {
        #expect(AppSection.station.title == "Station")
        #expect(AppSection.station.systemImage == "antenna.radiowaves.left.and.right")
    }

    @Test("Each section carries a stable accessibility identifier")
    func accessibilityIdentifiers() {
        #expect(AppSection.playlist.accessibilityIdentifier == "tab.nowPlaying")
        #expect(AppSection.onTour.accessibilityIdentifier == "tab.onTour")
        #expect(AppSection.liked.accessibilityIdentifier == "tab.liked")
        #expect(AppSection.station.accessibilityIdentifier == "tab.station")
    }
}

/// The light arm of `lcdActiveBrightness`, which is what made the tab tint
/// scheme-dependent: `1.24 × 1.21`, the host's deleted light correction folded into the
/// package by wxyc-ios-64#1085 and never tuned since (wallpaper-ios#43).
private nonisolated let lightLCDBrightness = 1.5004

/// The dark arm, the value every shipped theme was actually tuned against.
private nonisolated let darkLCDBrightness = 1.24

/// Every `lcdActiveBrightness` the tint has to survive, the two live arms included.
private nonisolated let lcdBrightnesses = [0.6, 1.0, darkLCDBrightness, 1.42, lightLCDBrightness]

/// Hoisted to file scope: a wide tuple array inside `@Test(arguments:)` blows the
/// type-checker, and these are read from an attribute, where an unqualified static
/// member of the enclosing type does not reliably resolve.
private nonisolated let tabTintCases: [(accent: Double, lcdAccent: Double, lcdActive: Double, expected: Double)] = [
    // No offset: full brightness whatever the accent's or the LCD's own.
    (accent: 0.35, lcdAccent: 0.35, lcdActive: 1.42, expected: 1.0),
    (accent: 0.35, lcdAccent: 0.35, lcdActive: lightLCDBrightness, expected: 1.0),
    // Raising has nowhere left to go: already at the top of the gamut.
    (accent: 0.8, lcdAccent: 0.5, lcdActive: 1.0, expected: 1.0),
    (accent: 1.0, lcdAccent: 0.8, lcdActive: darkLCDBrightness, expected: 1.0),
    // Lowering takes that fraction off full brightness.
    (accent: 0.5, lcdAccent: 0.8, lcdActive: 1.0, expected: 0.7),
    (accent: 0.6, lcdAccent: 0.8, lcdActive: lightLCDBrightness, expected: 0.8),
    // A large negative offset stops at black rather than going through it.
    (accent: 0.0, lcdAccent: 1.0, lcdActive: 0.6, expected: 0.0),
    (accent: 0.0, lcdAccent: 1.5, lcdActive: darkLCDBrightness, expected: 0.0),
]

@Suite("RootTabView tint")
struct RootTabViewTintTests {
    /// Seeded from the environment default rather than the memberwise initializer:
    /// `ThemeAppearance` is a submodule type with 13 stored properties, and
    /// keyword-constructing it here would make every field this test does not care
    /// about a host-side source break the moment Wallpaper adds one or drops a
    /// default. Mutating the fields under test keeps the host immune to both without
    /// a gitlink bump.
    private static func appearance(accent: Double, lcdAccent: Double, lcdActive: Double) -> ThemeAppearance {
        var appearance = EnvironmentValues().themeAppearance
        appearance.accentColor = AccentColor(hue: 120, saturation: 0.4, brightness: accent)
        appearance.lcdAccentColor = AccentColor(hue: 120, saturation: 0.4, brightness: lcdAccent)
        appearance.lcdActiveBrightness = lcdActive
        return appearance
    }

    /// Zero offset is full brightness, and a negative offset scales down from there.
    ///
    /// The tint no longer carries the LCD's own brightness: `lcdActiveBrightness`
    /// overdrives past 1 on purpose, which a glowing analyzer segment can spend and a
    /// flat tab glyph cannot — see ``tintStaysInGamut``.
    @Test("The tab tint is full brightness at zero offset, scaled down by a negative one", arguments: tabTintCases)
    func tabTintBrightness(accent: Double, lcdAccent: Double, lcdActive: Double, expected: Double) {
        let appearance = Self.appearance(accent: accent, lcdAccent: lcdAccent, lcdActive: lcdActive)

        #expect(abs(RootTabView.tabTintBrightness(for: appearance) - expected) < 0.000_001)
    }

    /// The regression this suite exists for. `Color(hue:saturation:brightness:)` clips
    /// the brightest channel at 1 and drags the authored saturation down with it, so a
    /// brightness above 1 does not render brighter — it renders greyer. At the light
    /// arm's 1.5004 an accent authored at S=0.4 reached the screen at S=0.1, which is
    /// why the accent read as lost in light mode and correct in dark: dark's 1.24
    /// clipped the same way, only a third as hard.
    ///
    /// Asserting the arithmetic alone is what let this ship — the old expectations were
    /// all satisfied while the top third of the slider rendered one identical colour.
    @Test("The tab tint never leaves the displayable brightness range", arguments: lcdBrightnesses)
    func tintStaysInGamut(lcdActive: Double) {
        for step in stride(from: -200, through: 100, by: 1) {
            let offset = Double(step) / 100
            let appearance = Self.appearance(accent: 1.0 + offset, lcdAccent: 1.0, lcdActive: lcdActive)
            let brightness = RootTabView.tabTintBrightness(for: appearance)

            #expect(brightness >= 0)
            #expect(brightness <= 1)
        }
    }

    /// Dark mode always looked right and light mode did not, for one reason: the tint
    /// read `lcdActiveBrightness`, the only scheme-dependent number in the chain. The
    /// tab tint is the accent, and the accent does not change with the color scheme, so
    /// neither may this.
    @Test("The tab tint does not depend on the color scheme", arguments: [-1.0, -0.5, -0.2, -0.01, 0.0, 0.3, 1.0])
    func tintIsSchemeIndependent(offset: Double) {
        let dark = Self.appearance(accent: 1.0 + offset, lcdAccent: 1.0, lcdActive: darkLCDBrightness)
        let light = Self.appearance(accent: 1.0 + offset, lcdAccent: 1.0, lcdActive: lightLCDBrightness)

        #expect(RootTabView.tabTintBrightness(for: dark) == RootTabView.tabTintBrightness(for: light))
    }

    /// Sweeps the slider from top to bottom: the tint must only ever get darker, and by
    /// no more than one slider step's worth, so there is no jump anywhere — including
    /// where the offset crosses zero.
    @Test("The tab tint changes smoothly across the whole offset range", arguments: lcdBrightnesses)
    func tabTintBrightnessIsContinuous(lcdActive: Double) {
        let step = 0.01
        let largestAllowedChange = step + 0.000_001
        var previous: Double?
        for offset in stride(from: 1.0, through: -1.0, by: -step) {
            let appearance = Self.appearance(accent: 1.0 + offset, lcdAccent: 1.0, lcdActive: lcdActive)
            let brightness = RootTabView.tabTintBrightness(for: appearance)
            if let previous {
                #expect(brightness <= previous)
                #expect(previous - brightness <= largestAllowedChange)
            }
            previous = brightness
        }
    }

    /// Every downward step of the slider has to move the value, with no plateau.
    ///
    /// A characterization pin, not a regression pin: it passed before the fix too,
    /// because the value it reads moved monotonically even while the *rendered* colour
    /// sat still. The dead zone the slider actually had is the same fact as the
    /// clipping, so ``tintStaysInGamut`` is what catches it; this one only stops a
    /// later mapping from introducing a flat step of its own.
    @Test("Lowering the offset moves the tint on every step, with no plateau", arguments: lcdBrightnesses)
    func loweringHasNoDeadZone(lcdActive: Double) {
        let step = 0.01
        var previous = RootTabView.tabTintBrightness(
            for: Self.appearance(accent: 1.0, lcdAccent: 1.0, lcdActive: lcdActive)
        )
        for offset in stride(from: -step, through: -0.9, by: -step) {
            let appearance = Self.appearance(accent: 1.0 + offset, lcdAccent: 1.0, lcdActive: lcdActive)
            let brightness = RootTabView.tabTintBrightness(for: appearance)

            #expect(brightness < previous)
            previous = brightness
        }
    }
}
