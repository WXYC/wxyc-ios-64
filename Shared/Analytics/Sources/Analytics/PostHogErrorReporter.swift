//
//  PostHogErrorReporter.swift
//  Analytics
//
//  ErrorReporter implementation that logs locally and sends each error to
//  PostHog, as both a structured ErrorEvent and a `$exception`. Every app
//  (iOS, watchOS and tvOS) installs this one.
//
//  Created by Jake Bromberg on 03/02/26.
//  Copyright © 2026 WXYC. All rights reserved.
//

import Foundation
import Logger

/// Reports errors to both the local log file and PostHog analytics.
///
/// PostHog gets two events per report through the injected ``AnalyticsService``:
/// a structured ``ErrorEvent`` (event name `"error"`), and a `$exception` for
/// error tracking, which ``ExceptionGate`` may drop. The report's static context
/// is the call site's dedupe label in that gate. See the package README for the
/// canonical error-event schema.
///
/// Set as `ErrorReporting.shared` at app launch to unify all error
/// reporting behind a single call.
public struct PostHogErrorReporter: ErrorReporter {
    public static let shared = PostHogErrorReporter()

    private let analytics: any AnalyticsService

    /// - Parameter analytics: The sink both events are captured on.
    ///   Defaults to ``StructuredPostHogAnalytics/shared``.
    public init(analytics: any AnalyticsService = StructuredPostHogAnalytics.shared) {
        self.analytics = analytics
    }

    public func report(
        _ error: any Error,
        context: StaticString,
        category: LogCategory,
        additionalData: [String: String]
    ) {
        Log(.error, category: category, "\(context): \(error)")

        analytics.captureReportedError(
            error,
            context: String(describing: context),
            category: category.rawValue,
            additionalData: additionalData,
            dedupeLabel: context
        )
    }
}
