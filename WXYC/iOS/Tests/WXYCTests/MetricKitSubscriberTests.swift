//
//  MetricKitSubscriberTests.swift
//  WXYC
//
//  Pins which MetricKit diagnostics the app forwards: hangs and kills by iOS,
//  which only MetricKit sees, and not other crashes, which PostHog's crash
//  handler already reports (#1167). Lives here and not in AnalyticsTests because the subscriber
//  is iOS-only and that package's suite runs on the macOS host.
//
//  Created by Jake Bromberg on 12/30/26.
//  Copyright © 2026 WXYC. All rights reserved.
//

import Analytics
import Foundation
import MetricKit
import Testing

@Suite("MetricKitSubscriber")
struct MetricKitSubscriberTests {
    @Test("A payload with a hang and a crash forwards only the hang")
    func forwardsHangsOnly() {
        let analytics = RecordingDiagnostics()
        let subscriber = MetricKitSubscriber(analytics: analytics)

        subscriber.didReceive([StubPayload(hangs: [StubHang()], crashes: [StubCrash()])])

        #expect(analytics.kinds == ["hang"])
    }

    @Test("A payload with a system kill and a crash forwards only the system kill")
    func forwardsSystemKills() {
        let analytics = RecordingDiagnostics()
        let subscriber = MetricKitSubscriber(analytics: analytics)

        subscriber.didReceive([StubPayload(hangs: [], crashes: [StubCrash(), StubSystemKill()])])

        #expect(analytics.kinds == ["system_kill"])
    }

    @Test("A payload with only a crash forwards nothing")
    func ignoresCrashes() {
        let analytics = RecordingDiagnostics()
        let subscriber = MetricKitSubscriber(analytics: analytics)

        subscriber.didReceive([StubPayload(hangs: [], crashes: [StubCrash()])])

        #expect(analytics.kinds.isEmpty)
    }
}

// MARK: - Test Doubles

/// The smallest call stack the mapper accepts, so a diagnostic that is forwarded cannot be
/// dropped for its JSON.
private nonisolated let diagnosticJSON = Data("""
{"callStackTree": {"callStacks": [{"threadAttributed": true, "callStackRootFrames": [
   {"binaryUUID": "AAAA", "offsetIntoBinaryTextSegment": 1, "sampleCount": 1, "binaryName": "WXYC", "address": 16}]}]}}
""".utf8)

private nonisolated final class StubHang: MXHangDiagnostic, @unchecked Sendable {
    override func jsonRepresentation() -> Data { diagnosticJSON }
}

private nonisolated final class StubCrash: MXCrashDiagnostic, @unchecked Sendable {
    override func jsonRepresentation() -> Data { diagnosticJSON }
}

private nonisolated final class StubSystemKill: MXCrashDiagnostic, @unchecked Sendable {
    override func jsonRepresentation() -> Data {
        Data("""
        {"callStackTree": {"callStacks": [{"threadAttributed": true, "callStackRootFrames": [
           {"binaryUUID": "AAAA", "offsetIntoBinaryTextSegment": 1, "sampleCount": 1, "binaryName": "WXYC", "address": 16}]}]},
         "diagnosticMetaData": {"exceptionType": 10, "signal": 9, "terminationReason": "Namespace SPRINGBOARD, Code 0x8badf00d"}}
        """.utf8)
    }
}

/// MetricKit offers no way to build a payload, so this overrides the parts the subscriber reads.
private nonisolated final class StubPayload: MXDiagnosticPayload, @unchecked Sendable {
    private let hangs: [MXHangDiagnostic]
    private let crashes: [MXCrashDiagnostic]

    init(hangs: [MXHangDiagnostic], crashes: [MXCrashDiagnostic]) {
        self.hangs = hangs
        self.crashes = crashes
        super.init()
    }

    required init?(coder: NSCoder) {
        fatalError("not used")
    }

    override var hangDiagnostics: [MXHangDiagnostic]? { hangs }
    override var crashDiagnostics: [MXCrashDiagnostic]? { crashes }
    override var timeStampBegin: Date { Date(timeIntervalSince1970: 1_800_000_000) }
    override var timeStampEnd: Date { Date(timeIntervalSince1970: 1_800_086_400) }
}

/// Records the `diagnostic_kind` of each captured event.
private nonisolated final class RecordingDiagnostics: AnalyticsService, @unchecked Sendable {
    private let lock = NSLock()
    private var _kinds: [String] = []

    var kinds: [String] { lock.withLock { _kinds } }

    func capture<T: AnalyticsEvent>(_ event: T) {
        lock.withLock { _kinds.append(event.properties?["diagnostic_kind"] as? String ?? T.name) }
    }

    func captureException(_ error: any Error, properties: [String: Any]?, dedupeLabel: StaticString) {}
}
