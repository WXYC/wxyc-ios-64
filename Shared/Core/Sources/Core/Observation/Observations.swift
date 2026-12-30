//
//  Observations.swift
//  Core
//
//  Backport of Swift 6's Observations type for iOS 18 compatibility.
//
//  Created by Jake Bromberg on 12/12/25.
//  Copyright © 2025 WXYC. All rights reserved.
//

import Foundation
import Observation
import Synchronization

/// A backport of the `Observations` struct for older OS versions.
/// It provides an `AsyncSequence` interface for observing changes to `@Observable` properties.
public struct Observations<Element: Sendable>: AsyncSequence, Sendable {
    public typealias Iterator = AsyncStream<Element>.Iterator
    
    private let stream: AsyncStream<Element>?
    
    public init(
        _ apply: @escaping @MainActor @Sendable () -> Element
    ) {
        if #available(iOS 26.0, macOS 26.0, tvOS 26.0, watchOS 26.0, *) {
           // On newer OS versions, this struct shouldn't ideally be used if the system one is available.
           // However, if we are shadowing it, we need our own implementation or a wrapper.
           // Since we can't easily alias based on availability at compile time for the type itself in this way,
           // we will provide our implementation which works on all versions.
           // It uses withObservationTracking which is the underlying mechanism.
           self.stream = Self.createStream(apply)
        } else {
           self.stream = Self.createStream(apply)
        }
    }

    public func makeAsyncIterator() -> Iterator {
        stream?.makeAsyncIterator() ?? AsyncStream { _ in }.makeAsyncIterator()
    }

    private static func createStream(_ apply: @escaping @MainActor @Sendable () -> Element) -> AsyncStream<Element> {
        AsyncStream { continuation in
            let loop = ObservationLoop(apply: apply, continuation: continuation)
            // Runs when the consuming task is cancelled or the last iterator goes away. The stream
            // drops this handler once it has run, and with it the last lasting reference to `loop`.
            continuation.onTermination = { _ in
                loop.terminate()
            }
            Task { @MainActor in
                loop.step()
            }
        }
    }

    /// Evaluates the tracked closure and re-registers for its next change, until the stream terminates.
    private final class ObservationLoop: Sendable {
        /// The tracked closure, or `nil` once the stream has terminated. Termination arrives on any
        /// thread, while `step()` runs on the main actor.
        private let apply: Mutex<(@MainActor @Sendable () -> Element)?>
        private let continuation: AsyncStream<Element>.Continuation

        init(apply: @escaping @MainActor @Sendable () -> Element, continuation: AsyncStream<Element>.Continuation) {
            self.apply = Mutex(apply)
            self.continuation = continuation
        }

        /// Stops the loop and releases the tracked closure along with everything it captured.
        func terminate() {
            // The closure is handed out of the lock so that its captures deallocate outside it.
            _ = apply.withLock { $0.take() }
        }

        @MainActor
        func step() {
            guard let apply = apply.withLock({ $0 }) else { return }

            // The observed object keeps `onChange` until its next mutation, which may never come,
            // so `onChange` must not keep the loop alive.
            let result = withObservationTracking {
                apply()
            } onChange: { [weak self] in
                Task { @MainActor in
                    self?.step()
                }
            }

            if case .terminated = continuation.yield(result) {
                terminate()
            }
        }
    }
}
