//
//  ObservationsTests.swift
//  Core
//
//  Tests for the Observations backport: that it delivers changes while it is
//  consumed, and lets go of the tracked closure as soon as it is not.
//
//  Created by Jake Bromberg on 12/29/26.
//  Copyright © 2026 WXYC. All rights reserved.
//

import CoreTesting
import Observation
import Testing
import Core

@Suite("Observations")
@MainActor
struct ObservationsTests {

    @Test("Delivers the initial value and every awaited change", .timeLimit(.minutes(1)))
    func deliversChanges() async {
        let source = Source()
        var iterator = Core.Observations { source.value }.makeAsyncIterator()

        #expect(await iterator.next() == 0)
        for expected in 1...3 {
            source.value = expected
            #expect(await iterator.next() == expected)
        }
    }

    @Test(
        "Ending consumption releases the tracked closure's captures without another mutation",
        .timeLimit(.minutes(1)),
        arguments: Ending.allCases
    )
    func releasesCaptures(ending: Ending) async {
        let source = Source()
        let probe = WeakProbe()

        await consumeFirstValue(ending: ending) {
            let captured = Probe()
            probe.object = captured
            return Core.Observations {
                withExtendedLifetime(captured) { source.value }
            }
        }

        #expect(await waitUntil(timeout: .seconds(10)) { @MainActor in probe.object == nil })
        // `source` outlives the check: the leak is the source holding the closure,
        // so letting it deallocate first would hide the bug.
        withExtendedLifetime(source) {}
    }

    @Test(
        "A mutation after consumption ends does not evaluate the tracked closure again",
        .timeLimit(.minutes(1)),
        arguments: Ending.allCases
    )
    func stopsEvaluating(ending: Ending) async {
        let source = Source()
        let evaluations = EvaluationCounter()

        await consumeFirstValue(ending: ending) {
            Core.Observations {
                evaluations.count += 1
                return source.value
            }
        }
        #expect(evaluations.count == 1)

        for value in 1...2 {
            source.value = value
            // Queued behind any evaluation the mutation scheduled on the main actor.
            await Task { @MainActor in }.value
            #expect(evaluations.count == 1)
        }
    }

    /// Consumes `makeObservations()` in a task until its first value arrives, then ends
    /// that task the way `ending` says and waits for it to finish.
    private func consumeFirstValue(
        ending: Ending,
        of makeObservations: () -> Core.Observations<Int>
    ) async {
        let (received, continuation) = AsyncStream<Void>.makeStream()
        let task = Task { [observations = makeObservations()] in
            for await _ in observations {
                continuation.yield()
                if ending == .breakingOut { break }
            }
        }

        for await _ in received { break }
        if ending == .cancelling { task.cancel() }
        await task.value
    }
}

// MARK: - Test Fixtures

/// The two ways a consumer stops: its task is cancelled, or it leaves the loop.
enum Ending: CaseIterable {
    case cancelling
    case breakingOut
}

@Observable
@MainActor
private final class Source {
    var value = 0
}

private final class Probe: Sendable {}

@MainActor
private final class WeakProbe {
    weak var object: Probe?
}

@MainActor
private final class EvaluationCounter {
    var count = 0
}
