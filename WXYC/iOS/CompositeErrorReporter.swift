//
//  CompositeErrorReporter.swift
//  WXYC
//
//  ErrorReporter implementation that sends each error to the local log and to
//  PostHog, as both an `error` event and a `$exception`.
//
//  Created by Jake Bromberg on 03/03/26.
//  Copyright © 2026 WXYC. All rights reserved.
//

import Analytics
import Foundation
import Logger

/// Reports errors to the local log and to PostHog.
///
/// PostHog gets two events per report: the `error` analytics event, and a `$exception` for error
/// tracking, which ``ExceptionGate`` may drop. `PostHogErrorReporter`, which watchOS and tvOS use,
/// sends only the first.
struct CompositeErrorReporter: ErrorReporter {
    private let analytics: any AnalyticsService

    /// - Parameter analytics: The sink PostHog reports go to. Defaults to
    ///   ``StructuredPostHogAnalytics/shared``.
    init(analytics: any AnalyticsService = StructuredPostHogAnalytics.shared) {
        self.analytics = analytics
    }

    func report(
        _ error: any Error,
        context: StaticString,
        category: LogCategory,
        additionalData: [String: String]
    ) {
        // 1. Local log
        Log(.error, category: category, "\(context): \(error)")

        // 2. PostHog. The static context is the call site's dedupe label.
        analytics.captureReportedError(
            error,
            context: String(describing: context),
            category: category.rawValue,
            additionalData: additionalData,
            dedupeLabel: context
        )
    }
}
