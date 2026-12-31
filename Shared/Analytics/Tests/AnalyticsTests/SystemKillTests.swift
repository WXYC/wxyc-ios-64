//
//  SystemKillTests.swift
//  Analytics
//
//  Pins which MetricKit crash diagnostics count as iOS killing the app, the
//  one kind of crash PostHog's own handler cannot see.
//
//  Created by Jake Bromberg on 12/30/26.
//  Copyright © 2026 WXYC. All rights reserved.
//

import Foundation
import Testing
@testable import Analytics

@Suite("SystemKill")
struct SystemKillTests {
    /// The reason text is not documented for MetricKit. Crash reports write the code in hex, and
    /// Apple's list of codes gives each in decimal too, so both have to be read.
    @Test("Each documented code is recognized", arguments: [
        ("Namespace SPRINGBOARD, Code 0x8badf00d", SystemKill.watchdog),
        ("Namespace SPRINGBOARD, Code 0x8BADF00D", .watchdog),
        ("Namespace FRONTBOARD, Code 0x000000008badf00d", .watchdog),
        ("FRONTBOARD 2343432205 <RBSTerminateContext| domain:10 code:0x8BADF00D explanation:scene-update>", .watchdog),
        ("Namespace RUNNINGBOARD, Code 0xdead10cc", .fileLock),
        ("RUNNINGBOARD 3735883980", .fileLock),
        ("Namespace RUNNINGBOARD, Code 0x2182bad2", .backgroundTask),
        ("Namespace RUNNINGBOARD, Code 562215634", .backgroundTask),
        ("Namespace RUNNINGBOARD, Code 0x2182bad3", .backgroundURLSession),
        ("Namespace RUNNINGBOARD, Code 0x2182bad4", .backgroundFetch),
        ("Namespace SPRINGBOARD, Code 0xc00010ff", .overheating),
    ])
    func recognizesDocumentedCodes(reason: String, kill: SystemKill) {
        #expect(SystemKill(diagnosticJSON: Self.json(reason: reason)) == kill)
    }

    @Test("Other terminations are not system kills", arguments: [
        "Namespace FRONTBOARD, Code 0xdeadfa11", // The user force-quit the app.
        "Namespace SPRINGBOARD, Code 0xbaddd15c", // Killed to free disk space.
        "Namespace SPRINGBOARD, Code 0x8badf00d1", // A longer number that starts with a known code.
        "Namespace SPRINGBOARD, Code 8badf00d", // Not a number without its prefix.
        "Namespace SIGNAL, Code 9",
        "",
    ])
    func ignoresOtherReasons(reason: String) {
        #expect(SystemKill(diagnosticJSON: Self.json(reason: reason)) == nil)
    }

    /// PostHog's crash handler can report all of these but `EXC_RESOURCE`, so a matching code must
    /// not send them twice. `EXC_RESOURCE` is out of scope, and nothing reports it.
    @Test("Only EXC_CRASH with SIGKILL is a system kill, whatever the reason says", arguments: [
        (10, 6), // EXC_CRASH, SIGABRT
        (1, 11), // EXC_BAD_ACCESS, SIGSEGV
        (1, 10), // EXC_BAD_ACCESS, SIGBUS
        (6, 5), // EXC_BREAKPOINT, SIGTRAP
        (11, 9), // EXC_RESOURCE, SIGKILL
        (12, 9), // EXC_GUARD, SIGKILL
    ])
    func ignoresOtherExceptionsAndSignals(exceptionType: Int, signal: Int) {
        let json = Self.json(exceptionType: exceptionType, signal: signal, reason: "Namespace SPRINGBOARD, Code 0x8badf00d")
        #expect(SystemKill(diagnosticJSON: json) == nil)
    }

    @Test("Missing or malformed metadata is not a system kill", arguments: [
        "not json",
        "{}",
        #"{"diagnosticMetaData": {"exceptionType": 10, "signal": 9}}"#,
        #"{"diagnosticMetaData": {"terminationReason": "Namespace SPRINGBOARD, Code 0x8badf00d"}}"#,
    ])
    func ignoresIncompleteMetadata(json: String) {
        #expect(SystemKill(diagnosticJSON: Data(json.utf8)) == nil)
    }

    private static func json(exceptionType: Int = 10, signal: Int = 9, reason: String) -> Data {
        Data(#"{"diagnosticMetaData": {"exceptionType": \#(exceptionType), "signal": \#(signal), "terminationReason": "\#(reason)"}}"#.utf8)
    }
}
