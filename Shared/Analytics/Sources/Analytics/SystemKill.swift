//
//  SystemKill.swift
//  Analytics
//
//  The causes for which iOS ends the app with SIGKILL and that are worth
//  reporting, recognized from a MetricKit crash diagnostic's JSON.
//
//  Created by Jake Bromberg on 12/30/26.
//  Copyright © 2026 WXYC. All rights reserved.
//

import Foundation

/// A reason iOS ended the app from outside, keyed by its documented termination code.
///
/// A process cannot catch SIGKILL, so PostHog's crash handler never sees these and MetricKit is
/// their only source. The list is an allowlist. Force-quits (`0xdeadfa11`) and kills to free disk
/// space (`0xbaddd15c`) are not faults in the app, and are left out along with any other code.
///
/// The codes are from Apple's
/// [EXC_CRASH (SIGKILL)](https://developer.apple.com/documentation/xcode/sigkill).
public enum SystemKill: UInt64, CaseIterable, Sendable {
    /// The app stopped responding, or took too long to launch.
    case watchdog = 0x8bad_f00d
    /// The app held a file lock or a SQLite lock while suspended.
    case fileLock = 0xdead_10cc
    /// A background task did not finish in time.
    case backgroundTask = 0x2182_bad2
    /// A background URL session did not finish in time.
    case backgroundURLSession = 0x2182_bad3
    /// A background fetch did not finish in time.
    case backgroundFetch = 0x2182_bad4
    /// The device was too hot.
    case overheating = 0xc000_10ff

    /// Recognizes a system kill in one crash diagnostic's `jsonRepresentation()`.
    ///
    /// - Returns: `nil` unless the diagnostic is an `EXC_CRASH` ended by `SIGKILL` whose
    ///   termination reason carries one of these codes. PostHog's crash handler can already report
    ///   most other signals and exception types, so accepting them would file one crash twice. The
    ///   exception is `EXC_RESOURCE` (a kill for using too much CPU, for example): that handler does
    ///   not monitor it, and it is left out here too, so nothing reports it.
    public init?(diagnosticJSON json: Data) {
        guard let root = try? JSONSerialization.jsonObject(with: json) as? [String: Any],
              let metaData = root["diagnosticMetaData"] as? [String: Any],
              metaData["exceptionType"] as? Int == Int(EXC_CRASH),
              metaData["signal"] as? Int == Int(SIGKILL),
              let reason = metaData["terminationReason"] as? String,
              let kill = Self.numbers(in: reason).compactMap(Self.init(rawValue:)).first
        else {
            return nil
        }
        self = kill
    }

    /// Every whole number in `reason`, hex (`0x8badf00d`) or decimal (`2343432205`). MetricKit's
    /// text is not documented, and Apple lists each code in both forms.
    private static func numbers(in reason: String) -> [UInt64] {
        reason.lowercased().split { !$0.isLetter && !$0.isNumber }.compactMap { word in
            word.hasPrefix("0x") ? UInt64(word.dropFirst(2), radix: 16) : UInt64(word)
        }
    }

    /// The exception type PostHog groups on. One per cause: a suspended app's stack looks the same
    /// whatever ended it, so a shared type would merge different causes into one issue.
    var exceptionType: String {
        switch self {
        case .watchdog: "WatchdogKill"
        case .fileLock: "FileLockKill"
        case .backgroundTask: "BackgroundTaskKill"
        case .backgroundURLSession: "BackgroundURLSessionKill"
        case .backgroundFetch: "BackgroundFetchKill"
        case .overheating: "OverheatingKill"
        }
    }

    /// The exception value: the cause in plain words, the same for every occurrence.
    var exceptionValue: String {
        switch self {
        case .watchdog: "iOS ended the app because it stopped responding"
        case .fileLock: "iOS ended the app because it held a file or database lock while suspended"
        case .backgroundTask: "iOS ended the app because a background task ran out of time"
        case .backgroundURLSession: "iOS ended the app because a background URL session ran out of time"
        case .backgroundFetch: "iOS ended the app because a background fetch ran out of time"
        case .overheating: "iOS ended the app because the device was too hot"
        }
    }
}
