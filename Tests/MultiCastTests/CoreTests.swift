import XCTest
@testable import MultiCast

/// XCTest mirror of the C core tests (the full suite and the 20-minute
/// two-clock simulation live in Tests/Core and run with `make core-test`).
final class RingBufferTests: XCTestCase {
    func testWraparoundPreservesOrder() throws {
        let ring = try XCTUnwrap(mc_ring_create(8))
        defer { mc_ring_destroy(ring) }
        var next: Float = 0, expect: Float = 0
        var input = [Float](repeating: 0, count: 10), output = [Float](repeating: 0, count: 10)
        for _ in 0..<100 {
            for i in 0..<5 { input[2 * i] = next; input[2 * i + 1] = -next; next += 1 }
            XCTAssertEqual(mc_ring_write(ring, input, 5), 5)
            XCTAssertEqual(mc_ring_read(ring, &output, 5), 5)
            for i in 0..<5 {
                XCTAssertEqual(output[2 * i], expect)
                XCTAssertEqual(output[2 * i + 1], -expect)
                expect += 1
            }
        }
    }

    func testOverflowDropsInsteadOfOverwriting() throws {
        let ring = try XCTUnwrap(mc_ring_create(8))
        defer { mc_ring_destroy(ring) }
        let input = [Float](repeating: 1, count: 24)
        XCTAssertEqual(mc_ring_write(ring, input, 12), 8)
        XCTAssertEqual(mc_ring_overflow_frames(ring), 4)
        XCTAssertEqual(mc_ring_fill(ring), 8)
    }

    func testConcurrentSPSC() throws {
        let ring = try XCTUnwrap(mc_ring_create(256))
        defer { mc_ring_destroy(ring) }
        let total = 500_000
        let done = expectation(description: "consumer")
        var ok = true
        let ringBits = UInt(bitPattern: ring)  // pass the pointer across threads
        Thread.detachNewThread {
            let r = OpaquePointer(bitPattern: ringBits)!
            var n = 0
            var buf = [Float](repeating: 0, count: 128)
            while n < total {
                let got = Int(mc_ring_read(r, &buf, 64))
                for i in 0..<got where buf[2 * i] != Float(n + i) { ok = false }
                n += got
            }
            done.fulfill()
        }
        var n = 0
        var buf = [Float](repeating: 0, count: 128)
        while n < total {
            let k = min(64, total - n)
            for i in 0..<k { buf[2 * i] = Float(n + i); buf[2 * i + 1] = 0 }
            var written = 0
            while written < k {
                written += buf.withUnsafeBufferPointer { p in
                    Int(mc_ring_write(ring, p.baseAddress! + 2 * written, UInt32(k - written)))
                }
            }
            n += k
        }
        wait(for: [done], timeout: 30)
        XCTAssertTrue(ok)
    }
}

final class DriftControllerTests: XCTestCase {
    /// Discrete plant: buffer filled at R·(1+drift), drained at R·(1+c).
    private func simulate(drift: Double, seconds: Double, startError: Double = 0) -> (error: Double, correction: Double) {
        let rate = 48_000.0, dt = 512.0 / rate, target = 2_000.0
        var pi = mc_pi()
        pi.p = mc_pi_default_params(rate)
        var fill = target + startError, c = 0.0
        mc_pi_reset(&pi, fill)
        var t = 0.0
        while t < seconds {
            fill += rate * dt * (1 + drift) - rate * dt * (1 + c)
            c = mc_pi_update(&pi, fill, target, dt)
            t += dt
        }
        return (fill - target, c)
    }

    func testTracksConstantDrift() {
        for drift in [0, 50e-6, -150e-6, 400e-6, -1000e-6] {
            let r = simulate(drift: drift, seconds: 600)
            XCTAssertLessThan(abs(r.error), 2, "drift \(drift)")
            XCTAssertEqual(r.correction, drift, accuracy: 2e-6, "drift \(drift)")
        }
    }

    func testRemovesOffset() {
        let r = simulate(drift: 0, seconds: 300, startError: 480)
        XCTAssertLessThan(abs(r.error), 1)
    }

    func testClampsCorrection() {
        var pi = mc_pi()
        pi.p = mc_pi_default_params(48_000)
        mc_pi_reset(&pi, 0)
        var c = 0.0
        for _ in 0..<10_000 { c = mc_pi_update(&pi, 1e6, 0, 0.01) }
        XCTAssertLessThanOrEqual(abs(c), pi.p.max_correction + 1e-12)
    }
}

/// A shortened version of Tests/Core/sim_two_clocks.c: two outputs on
/// different, drifting clocks must end up aligned to well under a millisecond.
final class TwoClockIntegrationTests: XCTestCase {
    func testTwoDriftingOutputsStayAligned() throws {
        let srcRate = 48_000.0 * (1 + 30e-6)
        let devices: [(nominal: Double, rate: Double, block: UInt32)] = [
            (48_000, 48_000 * (1 + 100e-6), 512),
            (44_100, 44_100 * (1 - 150e-6), 1024),
        ]
        let fan = try XCTUnwrap(mc_fanout_create())
        defer { mc_fanout_destroy(fan) }
        let consumers = try devices.map { try XCTUnwrap(mc_consumer_create(48_000, $0.nominal, 2.0, 60.0, 1e9)) }
        defer { consumers.forEach { mc_consumer_destroy($0) } }
        var routes: [OpaquePointer?] = consumers
        mc_fanout_set_routes(fan, &routes, UInt32(routes.count))
        defer { mc_fanout_set_routes(fan, nil, 0) }

        let block: UInt32 = 480
        var srcBlocks = 0.0, nSrc = 0.0
        var callbacks = [0.0, 0.0]
        var l = [Float](repeating: 0, count: 2048), r = [Float](repeating: 0, count: 2048)
        var latency = [Double](repeating: .nan, count: 2)

        while true {
            let tSrc = (srcBlocks + 1) * Double(block) / srcRate
            var tNext = tSrc, who = -1
            for d in 0..<2 {
                let t = callbacks[d] * Double(devices[d].block) / devices[d].rate
                if t < tNext { tNext = t; who = d }
            }
            if tNext >= 240 { break }
            if who < 0 {
                for i in 0..<Int(block) {
                    let n = nSrc + Double(i)
                    l[i] = 0
                    r[i] = Float((n / 48_000).truncatingRemainder(dividingBy: 1))
                }
                l.withUnsafeBufferPointer { lp in
                    r.withUnsafeBufferPointer { rp in
                        var ch: [UnsafePointer<Float>?] = [lp.baseAddress, rp.baseAddress]
                        mc_fanout_write(fan, &ch, 1, 2, block, UInt64((tSrc * 1e9).rounded()))
                    }
                }
                nSrc += Double(block); srcBlocks += 1
                continue
            }
            let dev = devices[who]
            l.withUnsafeMutableBufferPointer { lp in
                r.withUnsafeMutableBufferPointer { rp in
                    var out: [UnsafeMutablePointer<Float>?] = [lp.baseAddress, rp.baseAddress]
                    mc_consumer_render(consumers[who], &out, 2, dev.block, UInt64((tNext * 1e9).rounded()))
                }
            }
            if tNext > 200 {
                // Measure latency from a mid-block sample away from the ramp wrap.
                let j = Int(dev.block / 2)
                let ramp = Double(r[j])
                if ramp > 0.01 && ramp < 0.99 {
                    let play = tNext + Double(j) / dev.rate
                    let idx = ramp * 48_000
                    let k = ((play * srcRate - idx) / 48_000).rounded(.down)
                    latency[who] = play - (k * 48_000 + idx) / srcRate
                }
            }
            callbacks[who] += 1
        }
        XCTAssertFalse(latency.contains { $0.isNaN })
        XCTAssertEqual(latency[0], latency[1], accuracy: 0.0005, "devices should agree to < 0.5 ms")
        XCTAssertEqual(latency[0], 0.060, accuracy: 0.002, "latency should sit at the 60 ms target")
    }
}

final class AlignmentTests: XCTestCase {
    func testHigherReportedLatencyGetsLessBuffer() {
        let t = SyncController.targets(for: [
            .init(uid: "speaker", halLatencyMs: 20, trimMs: 0),
            .init(uid: "headphones", halLatencyMs: 180, trimMs: 0),
        ], baseMs: 40)
        // Headphones already lag by 160 ms in hardware: speaker waits 160 ms more.
        XCTAssertEqual(t["headphones"], 40)
        XCTAssertEqual(t["speaker"], 200)
    }

    func testNegativeTrimNeverDropsBelowBase() {
        let t = SyncController.targets(for: [
            .init(uid: "a", halLatencyMs: 0, trimMs: -200),
            .init(uid: "b", halLatencyMs: 0, trimMs: 50),
        ], baseMs: 30)
        XCTAssertEqual(t["a"], 30)
        XCTAssertEqual(t["b"], 280)
        XCTAssertGreaterThanOrEqual(t.values.min() ?? 0, 30)
    }

    func testFallbackExtraLatencyFrames() {
        let f = SyncController.extraLatencyFrames(for: [
            .init(uid: "a", halLatencyMs: 10, trimMs: 0),
            .init(uid: "b", halLatencyMs: 30, trimMs: 5),
        ], sampleRate: 48_000)
        XCTAssertEqual(f["b"], 0)
        XCTAssertEqual(f["a"], 720)   // (0−10) − (5−30) = 15 ms → 720 frames
    }
}

final class BatteryParsingTests: XCTestCase {
    func testParsesAirPodsStyleEntries() throws {
        let json = """
        {"SPBluetoothDataType":[{"device_connected":[
          {"Alex's AirPods Pro":{"device_batteryLevelLeft":"80%","device_batteryLevelRight":"75%"}},
          {"Kitchen Speaker":{"device_batteryLevelMain":"55%"}}
        ]}]}
        """
        let levels = BatteryMonitor.parse(Data(json.utf8))
        XCTAssertEqual(levels["alex's airpods pro"], "L 80% · R 75%")
        XCTAssertEqual(levels["kitchen speaker"], "55%")
    }
}

final class PresetStoreTests: XCTestCase {
    @MainActor
    func testSaveReplaceDelete() throws {
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "test.presets.\(UUID())"))
        let store = PresetStore(defaults: defaults)
        store.save(name: "Living room + Kitchen", uids: ["a", "b"], settings: [:])
        store.save(name: "living room + kitchen", uids: ["a", "b", "c"], settings: [:])
        XCTAssertEqual(store.presets.count, 1)
        XCTAssertEqual(store.presets.first?.deviceUIDs, ["a", "b", "c"])
        XCTAssertEqual(PresetStore(defaults: defaults).presets.count, 1, "persists")
        store.delete(store.presets[0])
        XCTAssertTrue(store.presets.isEmpty)
    }
}
