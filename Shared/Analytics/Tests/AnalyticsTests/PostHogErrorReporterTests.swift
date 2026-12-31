//
//  PostHogErrorReporterTests.swift
//  Analytics
//
//  Verifies PostHogErrorReporter emits the canonical ErrorEvent schema
//  (the `error` property key), so the error-event property keys don't drift
//  between build generations, and forwards each report as a `$exception` whose
//  dedupe label is the static context (#1201), so two call sites raising the
//  same error stay separate keys.
//
//  Created by Jake Bromberg on 07/06/26.
//  Copyright © 2026 WXYC. All rights reserved.
//

import Foundation
import Synchronization
import Testing
import Logger
@testable import Analytics
import AnalyticsTesting

@Suite("PostHogErrorReporter")
struct PostHogErrorReporterTests {

    @Test("Reports a structured ErrorEvent named `error` with unpacked NSError fields")
    func emitsCanonicalErrorEvent() throws {
        let mock = MockStructuredAnalytics()
        let reporter = PostHogErrorReporter(analytics: mock)
        let error = NSError(domain: "TestDomain", code: 42, userInfo: [
            NSLocalizedDescriptionKey: "boom",
        ])

        reporter.report(error, context: "WatchXYC", category: .network, additionalData: ["k": "v"])

        #expect(mock.capturedEventNames() == ["error"])
        #expect(mock.errorEvents.count == 1)

        let event = try #require(mock.errorEvents.first)
        #expect(event.error == "boom")
        #expect(event.context == "WatchXYC")
        #expect(event.code == 42)
        #expect(event.domain == "TestDomain")
        #expect(event.category == "Network")

        let props = try #require(event.properties)
        #expect(props["k"] as? String == "v")
    }

    @Test("Emitted properties use the canonical `error` key, not the legacy `description` key")
    func usesErrorKeyNotDescription() throws {
        let mock = MockStructuredAnalytics()
        let reporter = PostHogErrorReporter(analytics: mock)
        let error = NSError(domain: "TestDomain", code: 1, userInfo: [
            NSLocalizedDescriptionKey: "boom",
        ])

        reporter.report(error, context: "ctx", category: .general)

        let props = try #require(mock.errorEvents.first?.properties)
        #expect(props["error"] as? String == "boom")
        #expect(props["description"] == nil)
    }

    @Test("Sends one exception per report, carrying the context, category and additional data")
    func sendsException() throws {
        let mock = MockStructuredAnalytics()
        let reporter = PostHogErrorReporter(analytics: mock)

        reporter.report(
            NSError(domain: "TestDomain", code: 7),
            context: "feedbackEmail",
            category: .ui,
            additionalData: ["k": "v"]
        )

        #expect(mock.exceptions.count == 1)
        let exception = try #require(mock.exceptions.first)
        #expect((exception.error as NSError).code == 7)
        #expect(exception.properties == ["context": "feedbackEmail", "category": LogCategory.ui.rawValue, "k": "v"])
    }

    @Test("Gives two call sites that raise the same error different dedupe labels")
    func differentCallSitesGetDifferentLabels() {
        let mock = MockStructuredAnalytics()
        let reporter = PostHogErrorReporter(analytics: mock)
        let error = NSError(domain: "TestDomain", code: 1)

        reporter.report(error, context: "DiskCache data(for:): failed to read file", category: .caching)
        reporter.report(error, context: "DiskCache allMetadata", category: .caching)
        reporter.report(error, context: "DiskCache allMetadata", category: .caching)

        #expect(mock.dedupeLabels == [
            "DiskCache data(for:): failed to read file",
            "DiskCache allMetadata",
            "DiskCache allMetadata",
        ])
    }

    @Test("Writes one error line to the local log")
    func writesLocalLog() {
        let destination = RecordingDestination()
        Logger.addDestination(destination)
        defer { Logger.removeAllDestinations() }

        PostHogErrorReporter(analytics: MockStructuredAnalytics())
            .report(NSError(domain: "LocalLogTest", code: 9), context: "local log context", category: .network)

        // Other suites log at the same time, so only this report's lines count.
        let lines = destination.messages.filter { $0.contains("local log context: Error Domain=LocalLogTest") }
        #expect(lines.count == 1)
        #expect(lines.first.flatMap(LogLine.init)?.level == LogLevel.error.description)
    }
}

private final class RecordingDestination: LogDestination {
    private let recorded = Mutex<[String]>([])

    var messages: [String] { recorded.withLock { $0 } }

    func receive(level: LogLevel, category: LogCategory, message: String) {
        recorded.withLock { $0.append(message) }
    }
}
