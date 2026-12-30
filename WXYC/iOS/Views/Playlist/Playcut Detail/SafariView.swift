//
//  SafariView.swift
//  WXYC
//
//  SafariViewController wrapper for in-app browsing.
//
//  Created by Jake Bromberg on 12/06/25.
//  Copyright © 2025 WXYC. All rights reserved.
//

#if os(iOS)
import Core
import Logger
import SwiftUI
import SafariServices

/// Shows a web page in an `SFSafariViewController`.
///
/// `SFSafariViewController` raises an uncatchable exception for a URL that isn't http(s), so such a
/// URL gets a placeholder instead. Callers are expected to check the URL first.
struct SafariView: UIViewControllerRepresentable {
    let url: URL

    func makeUIViewController(context: Context) -> UIViewController {
        Self.makeViewController(for: url)
    }

    func updateUIViewController(_ uiViewController: UIViewController, context: Context) {}

    /// The Safari view controller for `url`, or a placeholder when Safari can't open it.
    static func makeViewController(for url: URL) -> UIViewController {
        guard url.isHTTPOrHTTPS else {
            Log(.error, category: .ui, "SafariView can't open a URL with scheme \(url.scheme ?? "none")")
            var configuration = UIContentUnavailableConfiguration.empty()
            configuration.text = "This link can’t be opened"
            let placeholder = UIViewController()
            placeholder.contentUnavailableConfiguration = configuration
            return placeholder
        }
        return SFSafariViewController(url: url)
    }
}
#endif
