import Foundation
import SwiftData
import Testing
@testable import prodline

@MainActor
@Suite("Sample numbers make way for real ones")
struct SampleCleanupTests {
    final class Source: @unchecked Sendable { var real = false }

    @Test func realNumbersClearTheSampleHistory() async throws {
        let ctx = try makeContext()
        let p = Project(name: "P", accentHex: 0x58CC02, startDate: Date.now.adding(days: -9), buildDays: 10, observeDays: 28)
        ctx.insert(p)
        let source = Source()
        let real = FakeClient { _ in payload(asOf: .now, visits: 19, extras: ["reports_sold": 0]) }
        let r = DataRefresher { project -> (client: any MetricsClient, isSample: Bool) in
            if source.real { return (real, false) }
            return (SampleMetricsClient(seed: DataRefresher.sampleSeed(project), start: project.startDate), true)
        }

        await r.refresh(projects: [p], context: ctx, force: true)
        let sampled = p.snapshots?.count ?? 0
        #expect(sampled > 5)
        #expect((p.latestSnapshot?.visits ?? 0) > 1000)

        // The start moved after the sample points were made: they're still recognised.
        p.startDate = p.startDate.adding(days: 2)
        source.real = true
        await r.refresh(projects: [p], context: ctx, force: true)
        #expect(p.snapshots?.count == 1)
        #expect(p.latestSnapshot?.visits == 19)
        #expect(real.sinceSeen == [nil]) // the real history backfills from scratch
    }

    @Test func realNumbersAreNeverMistakenForSamples() {
        let seed = 12_345
        let sample = SampleMetricsClient(seed: seed, start: .now.adding(days: -20))
        for day in [0.0, 1, 3.5, 9, 40, 300] {
            let v = sample.values(at: Date.now.adding(days: -20).addingTimeInterval(day * 86_400))
            #expect(SampleMetricsClient.produced(seed: seed, visits: v.0, social: v.1, revenue: v.2))
        }
        #expect(!SampleMetricsClient.produced(seed: seed, visits: 19, social: 0, revenue: 0))
        #expect(!SampleMetricsClient.produced(seed: seed, visits: 4_000, social: 2_100, revenue: 12))
        let v = sample.values(at: .now)
        #expect(!SampleMetricsClient.produced(seed: seed + 1, visits: v.0, social: v.1, revenue: v.2))
    }

    /// NK-Ampel's API dates today's history point at 23:59: live points still go in between.
    @Test func aHistoryPointLaterTodayDoesNotHoldBackLivePoints() async throws {
        let ctx = try makeContext()
        let now = Calendar.current.startOfDay(for: .now).addingTimeInterval(12 * 3600)
        let p = Project(name: "P", accentHex: 0xFDF8EE, startDate: now.adding(days: -9), buildDays: 10, observeDays: 28)
        ctx.insert(p)
        let endOfDay = Calendar.current.startOfDay(for: now).addingTimeInterval(86_400 - 60)
        let client = FakeClient { n in
            payload(asOf: now.addingTimeInterval(Double(n - 1) * 20 * 60), visits: Double(10 + n),
                    history: [.init(asOf: endOfDay, metrics: [.init(key: "visits", value: 19)])])
        }
        let r = DataRefresher { _ in (client, false) }
        await r.refresh(projects: [p], context: ctx, force: true, now: now)
        await r.refresh(projects: [p], context: ctx, force: true, now: now.addingTimeInterval(20 * 60))
        #expect(p.snapshots?.count == 3) // the 23:59 point and both live ones
    }
}
