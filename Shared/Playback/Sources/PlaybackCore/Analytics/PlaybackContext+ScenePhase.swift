//
//  PlaybackContext+ScenePhase.swift
//  Playback
//
//  Derives the `context` that playback analytics report from the scene phase
//  the app is entering.
//
//  Created by Jake Bromberg on 12/29/26.
//  Copyright © 2026 WXYC. All rights reserved.
//

import Core
import SwiftUI

public extension PlaybackContext {
    /// The context a scene phase establishes, or `nil` when the phase says
    /// nothing about whether the app is on screen.
    ///
    /// `.inactive` is the `nil` case: on watchOS it covers the wrist-down,
    /// Always On display, where the app is still showing. See
    /// `ForegroundVisibility`.
    ///
    /// - Parameter phase: The `ScenePhase` the app is entering.
    init?(entering phase: ScenePhase) {
        switch ForegroundVisibility(entering: phase) {
        case .onScreen: self = .foreground
        case .offScreen: self = .background
        case .noChange: return nil
        }
    }
}
