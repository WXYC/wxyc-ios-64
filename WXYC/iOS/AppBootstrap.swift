//
//  AppBootstrap.swift
//  WXYC
//
//  One-time launch setup — analytics and error reporting — extracted from
//  WXYCApp so the iOS and native-macOS @main entry points share exactly one
//  bootstrap path and can't drift.
//
//  Created by Jake Bromberg on 08/24/26.
//  Copyright © 2026 WXYC. All rights reserved.
//

import Analytics
import AppServices
import Logger

enum AppBootstrap {
    /// Starts PostHog, which also installs its crash handler, and on iOS subscribes to
    /// MetricKit's reports of hangs and of iOS killing the app.
    static func setUpAnalytics() {
        AnalyticsBootstrap.start(
            apiKey: AppConfiguration.defaults.posthogApiKey,
            host: AppConfiguration.defaults.posthogHost
        )
        #if os(iOS)
        MetricKitSubscriber.shared.start()
        #endif
    }

    /// Installs the shared error reporter and forwards warning and error log lines to PostHog Logs.
    static func setUpErrorReporting() {
        ErrorReporting.shared = PostHogErrorReporter.shared
        Logger.addDestination(PostHogLogsDestination())
    }
}
