//
//  DebugMetricsProviderTests.swift
//  DebugPanel
//
//  Tests that the HUD's CPU sampling gives back every Mach thread port it is
//  handed, so leaving the HUD open does not accumulate port rights.
//
//  Created by Jake Bromberg on 12/29/26.
//  Copyright © 2026 WXYC. All rights reserved.
//

import Darwin
import Testing
@testable import DebugPanel

@Suite("DebugMetricsProvider CPU sampling")
@MainActor
struct DebugMetricsProviderTests {
    /// `task_threads` hands the caller one send right per thread. The main thread
    /// is alive for every sample, so rights kept across samples add up on its port.
    @Test("Sampling does not accumulate send rights on a live thread's port")
    func releasesThreadPorts() throws {
        let sampleCount = 200
        let provider = DebugMetricsProvider()
        let mainThread = pthread_mach_thread_np(pthread_self())
        let before = try sendRightCount(of: mainThread)

        for _ in 0..<sampleCount {
            _ = provider.measureCPUUsage()
        }

        let growth = try sendRightCount(of: mainThread) - before
        #expect(growth < sampleCount / 2, "\(growth) send rights kept over \(sampleCount) samples")
    }

    private func sendRightCount(of port: mach_port_t) throws -> Int {
        var references: mach_port_urefs_t = 0
        try #require(mach_port_get_refs(mach_task_self_, port, MACH_PORT_RIGHT_SEND, &references) == KERN_SUCCESS)
        return Int(references)
    }
}
