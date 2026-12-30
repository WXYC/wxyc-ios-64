//
//  StreamingButtonTests.swift
//  WXYC
//
//  Tests that only http(s) URLs reach SFSafariViewController, which crashes the
//  app for any other scheme, from the streaming buttons on the playcut detail.
//
//  Created by Jake Bromberg on 12/29/26.
//  Copyright © 2026 WXYC. All rights reserved.
//

import Core
import Foundation
import SafariServices
import Testing
@testable import WXYC

@Suite("StreamingButton and SafariView URL schemes")
@MainActor
struct StreamingButtonTests {

    @Test("a non-web URL on the service's own host gives no link", arguments: nonWebURLs)
    func gatesNonWebURL(urlString: String) throws {
        let url = try #require(URL(string: urlString))
        let button = StreamingButton(service: .soundcloud, url: url, isLoading: false)

        #expect(button.gatedURL == nil)
    }

    @Test("a web URL on the service's own host is linked", arguments: webURLs)
    func passesWebURL(urlString: String) throws {
        let url = try #require(URL(string: urlString))
        let button = StreamingButton(service: .soundcloud, url: url, isLoading: false)

        #expect(button.gatedURL == url)
    }

    @Test("SafariView shows a placeholder for a non-web URL", arguments: nonWebURLs + ["about:blank"])
    func safariViewRejectsNonWebURL(urlString: String) throws {
        let url = try #require(URL(string: urlString))

        #expect(!(SafariView.makeViewController(for: url) is SFSafariViewController))
    }

    @Test("SafariView opens a web URL in Safari", arguments: webURLs)
    func safariViewOpensWebURL(urlString: String) throws {
        let url = try #require(URL(string: urlString))

        #expect(SafariView.makeViewController(for: url) is SFSafariViewController)
    }
}

// MARK: - Fixtures

private nonisolated let nonWebURLs = [
    "//soundcloud.com/chuquimamanicondori/call-your-name",
    "soundcloud://soundcloud.com/chuquimamanicondori/call-your-name",
    "javascript://soundcloud.com/%0Aalert(1)",
]

private nonisolated let webURLs = [
    "https://soundcloud.com/chuquimamanicondori/call-your-name",
    "HTTPS://soundcloud.com/chuquimamanicondori/call-your-name",
    "HTTP://SOUNDCLOUD.COM/chuquimamanicondori/call-your-name",
]
