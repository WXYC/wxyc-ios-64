//
//  URL+Web.swift
//  Core
//
//  Identifies URLs that a web browser can open.
//
//  Created by Jake Bromberg on 12/29/26.
//  Copyright © 2026 WXYC. All rights reserved.
//

import Foundation

public extension URL {
    /// Whether this URL's scheme is `http` or `https`, in any case.
    ///
    /// `SFSafariViewController` raises an uncatchable exception for any other scheme, and for a
    /// URL with none, such as the scheme-relative `//soundcloud.com/track`.
    var isHTTPOrHTTPS: Bool {
        switch scheme?.lowercased() {
        case "http", "https": true
        default: false
        }
    }
}
