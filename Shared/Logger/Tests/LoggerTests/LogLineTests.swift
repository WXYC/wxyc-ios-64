//
//  LogLineTests.swift
//  Logger
//
//  Tests for LogLine: splitting a formatted line into its parts, refusing lines
//  without a tag, and reading back what Logger itself writes.
//
//  Created by Jake Bromberg on 12/30/26.
//  Copyright © 2026 WXYC. All rights reserved.
//

import Foundation
import Testing
@testable import Logger

@Suite("LogLine")
struct LogLineTests {
    @Test("A formatted line splits into timestamp, category, level and body", arguments: [
        "Stream stalled after 12s",
        "tuple [a, b] and [more] text",
        "first line\nsecond line",
        "",
    ])
    func splitsFormattedLine(body: String) throws {
        let line = try #require(LogLine(
            "2026-06-02 12:34:56.789 SomeFile.swift:42 someFunction(_:) [Playback/ERROR] \(body)"
        ))

        #expect(line.timestamp == "2026-06-02 12:34:56.789")
        #expect(line.category == .playback)
        #expect(line.level == LogLevel.error.description)
        #expect(line.body == body)
    }

    @Test("A line without a category/level tag does not parse", arguments: [
        "no prefix here",
        "a continuation line with [brackets] in it",
        "2026-06-02 12:34:56.789 SomeFile.swift:42 someFunction() [Playback] no level",
        "",
    ])
    func refusesUntaggedLine(line: String) {
        #expect(LogLine(line) == nil)
    }
}

extension LoggerGlobalStateTests {
    /// Nested under the global-state parent because it registers a destination.
    @Suite("LogLine round trip")
    struct LogLineRoundTripTests {
        /// The parser and `Logger`'s formatter live apart, so this is what fails when one moves
        /// without the other.
        @Test("Parses the line Logger writes, for every level", arguments: [
            LogLevel.debug, .info, .warning, .error,
        ])
        func parsesLoggerOutput(level: LogLevel) throws {
            let destination = RecordingDestination()
            Logger.addDestination(destination)
            defer { Logger.removeAllDestinations() }
            let body = "round trip \(UUID().uuidString)"

            Logger()(level, category: .network, body)

            let message = try #require(destination.messages.first { $0.message.contains(body) }).message
            let line = try #require(LogLine(message))
            #expect(line.category == .network)
            #expect(line.level == level.description)
            #expect(line.body == body)
            #expect(message.hasPrefix(line.timestamp + " LogLineTests.swift:"))
        }
    }
}
