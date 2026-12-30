//
//  MetricKitSubscriber.swift
//  Analytics
//
//  Forwards MetricKit hang diagnostics to PostHog as `$exception` events.
//  iOS only.
//
//  Created by Jake Bromberg on 10/18/26.
//  Copyright © 2026 WXYC. All rights reserved.
//

#if os(iOS)
import Foundation
import Logger
import MetricKit

/// Subscribes to `MXMetricManager` and captures each hang diagnostic through the injected
/// ``AnalyticsService``.
///
/// Crash diagnostics are ignored on purpose. PostHog's own crash handler reports the same crash
/// on the next launch (see ``AnalyticsBootstrap``), with a different type and stack, so
/// forwarding both would file every crash as two issues.
public final class MetricKitSubscriber: NSObject, MXMetricManagerSubscriber, Sendable {
    public static let shared = MetricKitSubscriber()

    private let analytics: any AnalyticsService

    public init(analytics: any AnalyticsService = StructuredPostHogAnalytics.shared) {
        self.analytics = analytics
    }

    /// Registers with MetricKit, which then delivers payloads on later launches too.
    public func start() {
        MXMetricManager.shared.add(self)
    }

    public func didReceive(_ payloads: [MXDiagnosticPayload]) {
        for payload in payloads {
            let period = DateInterval(start: payload.timeStampBegin, end: max(payload.timeStampBegin, payload.timeStampEnd))
            for diagnostic in payload.hangDiagnostics ?? [] {
                forward(json: diagnostic.jsonRepresentation(), period: period)
            }
        }
    }

    private func forward(json: Data, period: DateInterval) {
        let appBinaryName = Bundle.main.object(forInfoDictionaryKey: "CFBundleExecutable") as? String
        guard let event = MetricKitDiagnosticMapper.event(json: json, appBinaryName: appBinaryName, period: period) else {
            Log(.error, category: .general, "Dropped MetricKit hang diagnostic: its JSON (\(json.count) bytes) mapped to no event")
            return
        }
        analytics.capture(event)
    }
}
#endif
