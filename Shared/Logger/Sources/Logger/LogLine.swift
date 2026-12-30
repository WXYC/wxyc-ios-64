//
//  LogLine.swift
//  Logger
//
//  Parses the line format `Logger` writes back into its parts. The one reader
//  of that format, for code that receives formatted lines: log destinations
//  that forward only the message, and the bug report that re-reads log files.
//
//  Created by Jake Bromberg on 12/30/26.
//  Copyright © 2026 WXYC. All rights reserved.
//

import Foundation

/// One line of `Logger` output, split into its parts.
///
/// `Logger` writes `"<date> <time> <file>:<line> <function> [<category>/<level>] <body>"`. The
/// first `"] "` in the line closes the tag, because nothing before the tag contains one, so a
/// body that itself holds brackets stays whole.
public struct LogLine: Equatable, Sendable {
    /// The date and time as written: `yyyy-MM-dd HH:mm:ss.SSS` in the device's zone at the time,
    /// with no zone recorded.
    public let timestamp: String
    /// The category the message was logged under.
    public let category: LogCategory
    /// The severity as written, which is ``LogLevel/description``.
    public let level: String
    /// The message the caller logged, without the prefix.
    public let body: String

    /// Parses a formatted line.
    ///
    /// - Parameter line: A line as `Logger` formatted it.
    /// - Returns: `nil` when the line has no `[<category>/<level>] ` tag, such as the second and
    ///   later lines of a multi-line message read back from a log file.
    public init?(_ line: String) {
        guard let close = line.range(of: "] "),
              let open = line[..<close.lowerBound].lastIndex(of: "[") else { return nil }
        let tag = line[line.index(after: open)..<close.lowerBound].split(separator: "/")
        guard tag.count == 2 else { return nil }
        timestamp = line[..<open].split(separator: " ", maxSplits: 2).prefix(2).joined(separator: " ")
        category = LogCategory(rawValue: String(tag[0]))
        level = String(tag[1])
        body = String(line[close.upperBound...])
    }
}
