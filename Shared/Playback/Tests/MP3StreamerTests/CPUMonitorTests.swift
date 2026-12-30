//
//  CPUMonitorTests.swift
//  Playback
//
//  Tests that CPUMonitor gives back every Mach thread port it is handed. The
//  monitor samples every few seconds for as long as audio plays, so a right kept
//  per sample accumulates for the length of a listening session.
//
//  Created by Jake Bromberg on 12/29/26.
//  Copyright © 2026 WXYC. All rights reserved.
//

import Darwin
import Testing
@testable import MP3StreamerModule

#if !os(watchOS)

/// `task_threads` hands the caller one send right per thread. The two tests cover
/// the two ways of keeping them that the kernel records differently.
@Suite("CPUMonitor", .serialized)
@MainActor
struct CPUMonitorTests {
    private static let sampleCount = 200

    /// A thread that stays alive keeps a single port name, so rights kept across
    /// samples raise that name's reference count and leave the number of names
    /// unchanged. The main thread is alive for every sample.
    @Test("Sampling does not accumulate send rights on a live thread's port")
    func releasesRightsToLiveThreads() throws {
        let monitor = CPUMonitor { _ in }
        let mainThread = pthread_mach_thread_np(pthread_self())
        let before = try sendRightCount(of: mainThread)

        for _ in 0..<Self.sampleCount {
            #expect(monitor.getCPUUsage() >= 0)
        }

        // Compared with the sample count rather than with zero: other code in the
        // process may briefly hold a right of its own, but only a leak adds one
        // per sample.
        let growth = try sendRightCount(of: mainThread) - before
        #expect(growth < Self.sampleCount / 2, "\(growth) send rights kept over \(Self.sampleCount) samples")
    }

    #if os(iOS) || os(macOS) // thread_resume is unavailable on tvOS.
    /// A right kept after its thread exits turns into a dead name, which occupies
    /// an entry in the process's port table until it is released. This is how the
    /// leak uses up the table.
    @Test("Sampling leaves no dead names behind for threads that exit")
    func releasesRightsToExitedThreads() throws {
        let monitor = CPUMonitor { _ in }
        let before = try deadNameCount()

        for _ in 0..<Self.sampleCount {
            // Created suspended, so the thread is certain to exist during the sample.
            var thread: pthread_t?
            try #require(pthread_create_suspended_np(&thread, nil, { _ in nil }, nil) == 0)
            let created = try #require(thread)
            #expect(monitor.getCPUUsage() >= 0)
            try #require(thread_resume(pthread_mach_thread_np(created)) == KERN_SUCCESS)
            try #require(pthread_join(created, nil) == 0)
        }

        let growth = try deadNameCount() - before
        #expect(growth < Self.sampleCount / 2, "\(growth) dead names left by \(Self.sampleCount) exited threads")
    }
    #endif

    // MARK: - Port Accounting

    private func sendRightCount(of port: mach_port_t) throws -> Int {
        var references: mach_port_urefs_t = 0
        try #require(mach_port_get_refs(mach_task_self_, port, MACH_PORT_RIGHT_SEND, &references) == KERN_SUCCESS)
        return Int(references)
    }

    private func deadNameCount() throws -> Int {
        var names: mach_port_name_array_t?
        var nameCount: mach_msg_type_number_t = 0
        var types: mach_port_type_array_t?
        var typeCount: mach_msg_type_number_t = 0
        try #require(mach_port_names(mach_task_self_, &names, &nameCount, &types, &typeCount) == KERN_SUCCESS)
        defer {
            vm_deallocate(
                mach_task_self_,
                vm_address_t(bitPattern: names),
                vm_size_t(Int(nameCount) * MemoryLayout<mach_port_name_t>.stride)
            )
            vm_deallocate(
                mach_task_self_,
                vm_address_t(bitPattern: types),
                vm_size_t(Int(typeCount) * MemoryLayout<mach_port_type_t>.stride)
            )
        }

        // MACH_PORT_TYPE_DEAD_NAME, which Swift cannot import: it is defined by a
        // function-like macro.
        let deadName = mach_port_type_t(1) << (MACH_PORT_RIGHT_DEAD_NAME + 16)
        return UnsafeBufferPointer(start: types, count: Int(typeCount)).count { $0 & deadName != 0 }
    }
}

#endif // !os(watchOS)
