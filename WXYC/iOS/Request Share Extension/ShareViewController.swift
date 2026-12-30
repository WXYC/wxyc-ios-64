//
//  ShareViewController.swift
//  WXYC
//
//  View controller for share extension entry point.
//
//  Created by Jake Bromberg on 11/24/25.
//  Copyright © 2025 WXYC. All rights reserved.
//

import Analytics
import AppServices
import UIKit
import SwiftUI
import MusicShareKit
import Logger
import WXYCIntents

@objc(ShareViewController)
class ShareViewController: UIViewController {

    override func viewDidLoad() {
        super.viewDidLoad()
        Log(.info, "ShareViewController viewDidLoad started")

        // AppServices links WXYCIntents into this process, so the system may
        // ask it to resolve a concert.
        AppIntentsDependencies.registerConcertsFetchingForShareExtension()

        // Configure MusicShareKit. keychainAccessGroup resolves to nil in this
        // target today: ShareExtension.entitlements is referenced zero times in
        // project.pbxproj (#905), so the extension holds no keychain entitlement
        // and gets the process default. That means it does NOT share the main
        // app's session — see #1008 before assuming otherwise.
        //
        // Safe to call on every presentation: configure(_:) is a once-per-
        // process no-op after its first call (#956), so the extension keeps
        // reusing the first presentation's AuthenticationService — and
        // whatever cachedSession it accumulates — across the whole process
        // instead of rebuilding a fresh, unauthenticated one (and re-minting
        // an orphaned anonymous user on a Keychain-miss device, #948) on
        // every share.
        MusicShareKit.configure(MusicShareKitConfiguration(
            requestOMaticURL: AppConfiguration.defaults.requestOMaticUrl,
            authBaseURL: AppConfiguration.defaults.apiBaseUrl,
            keychainAccessGroup: AppConfiguration.keychainAccessGroup,
            featureFlagProvider: PostHogFeatureFlagProvider.shared,
            analyticsService: StructuredPostHogAnalytics.shared
        ))

        // Create SwiftUI view with extension context
        Log(.info, "extensionContext: \(String(describing: extensionContext))")
        let shareView = ShareExtensionView(extensionContext: extensionContext)
        let hostingController = UIHostingController(rootView: shareView)
        Log(.info, "Created UIHostingController")
        
        // Embed the hosting controller
        addChild(hostingController)
        view.addSubview(hostingController.view)
        
        hostingController.view.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            hostingController.view.topAnchor.constraint(equalTo: view.topAnchor),
            hostingController.view.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            hostingController.view.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            hostingController.view.trailingAnchor.constraint(equalTo: view.trailingAnchor)
        ])
        
        hostingController.didMove(toParent: self)

        // Make the hosting controller's view transparent so our SwiftUI background shows
        hostingController.view.backgroundColor = .clear
        hostingController.view.isOpaque = false
        view.backgroundColor = .clear
        view.isOpaque = false
    }
}
