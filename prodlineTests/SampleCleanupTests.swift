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
}
