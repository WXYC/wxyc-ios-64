//
//  MetricKitSubscriber.swift
//  Analytics
//
//  Forwards MetricKit hang diagnostics, and crash diagnostics that record iOS
//  killing the app, to PostHog as `$exception` events. iOS only.
//
//  Created by Jake Bromberg on 10/18/26.
//  Copyright © 2026 WXYC. All rights reserved.
//

#if os(iOS)
import Foundation
import Logger
import MetricKit

/// Subscribes to `MXMetricManager` and captures each hang, and each kill by iOS, through the
/// injected ``AnalyticsService``.
///
/// A crash diagnostic is forwarded only when it is a ``SystemKill``, which no handler inside the
/// app can see. Every other crash is ignored on purpose. PostHog's own crash handler reports it on
/// the next launch (see ``AnalyticsBootstrap``), with a different type and stack, so forwarding
/// both would file it as two issues.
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
                forward(.hang, json: diagnostic.jsonRepresentation(), period: period)
            }
            for diagnostic in payload.crashDiagnostics ?? [] {
                let json = diagnostic.jsonRepresentation()
                if let kill = SystemKill(diagnosticJSON: json) {
                    forward(.systemKill(kill), json: json, period: period)
                }
            }
        }
    }

    private func forward(_ kind: MetricKitDiagnosticMapper.Kind, json: Data, period: DateInterval) {
        let appBinaryName = Bundle.main.object(forInfoDictionaryKey: "CFBundleExecutable") as? String
        guard let event = MetricKitDiagnosticMapper.event(kind: kind, json: json, appBinaryName: appBinaryName, period: period) else {
            Log(.error, category: .general, "Dropped MetricKit \(kind) diagnostic: its JSON (\(json.count) bytes) mapped to no event")
            return
        }
        analytics.capture(event)
    }
}
#endif
