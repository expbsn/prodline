import Foundation
import SwiftData
import SwiftUI
#if canImport(BackgroundTasks)
import BackgroundTasks
#endif

/// Pulls metrics from every active project.
/// - Foreground: every `AppSettings.refreshSeconds` (default 30 s) while active, plus immediately on activation.
///   Integrations reuse a service's answer for 15 minutes (`IntegrationCache`); pull to refresh asks again.
/// - Background: opportunistic BGAppRefresh (iOS decides when; typically 15+ min).
/// - Failing endpoints back off exponentially (30 s … 15 min) or honor `Retry-After`.
@Observable
final class DataRefresher {
    static let minGap: TimeInterval = 10
    static let historyStoreGap: TimeInterval = 15 * 60
    static let maxBackoff: TimeInterval = 15 * 60
    static let backgroundTaskID = "expbsn.app.prodline.refresh"

    enum Status: Equatable {
        case sample
        case live(Date)
        case failing(String, retryAt: Date)
    }

    var latest: [UUID: MetricsPayload] = [:]
    var status: [UUID: Status] = [:]
    var isRefreshing = false
    var lastRefresh: Date?

    private(set) var failures: [UUID: Int] = [:]
    private var nextAttempt: [UUID: Date] = [:]
    private let clientProvider: (Project) -> (client: any MetricsClient, isSample: Bool)

    init(clientProvider: ((Project) -> (client: any MetricsClient, isSample: Bool))? = nil) {
        self.clientProvider = clientProvider ?? Self.defaultClient
    }

    static func defaultClient(for project: Project) -> (client: any MetricsClient, isSample: Bool) {
        // The key is optional: public endpoints (like a JSON file on GitHub) don't need one.
        var endpoint: (any MetricsClient)?
        if project.hasEndpoint, let url = URL(string: project.endpoint.trimmingCharacters(in: .whitespaces)) {
            endpoint = RESTMetricsClient(url: url, apiKey: Keychain.get(project.id.uuidString) ?? "")
        }
        let integrations = project.integrations
        if !integrations.isEmpty {
            return (IntegrationsClient(integrations: integrations.map { ($0, Keychain.get($0.keychainAccount) ?? "") },
                                       start: project.startDate, endpoint: endpoint), false)
        }
        if let endpoint { return (endpoint, false) }
        return (SampleMetricsClient(seed: sampleSeed(project), start: project.startDate), true)
    }

    static func sampleSeed(_ project: Project) -> Int { Int(project.id.uuid.0) * 256 + Int(project.id.uuid.1) }

    /// Sample numbers stored before the project had a real source. Once real numbers come in they'd share a
    /// chart with them (a made-up climb to thousands, then a drop to the real figure), so they go.
    func dropSampleSnapshots(of project: Project, context: ModelContext) {
        let seed = Self.sampleSeed(project)
        let fake = (project.snapshots ?? []).filter {
            $0.extras.isEmpty && SampleMetricsClient.produced(seed: seed, visits: $0.visits, social: $0.socialViews, revenue: $0.revenue)
        }
        guard !fake.isEmpty else { return }
        let ids = Set(fake.map(\.persistentModelID))
        project.snapshots?.removeAll { ids.contains($0.persistentModelID) }
        for s in fake { context.delete(s) }
    }

    private struct Job: Sendable {
        let id: UUID
        let client: any MetricsClient
        let isSample: Bool
        let since: Date?
    }

    func refresh(projects: [Project], context: ModelContext, force: Bool = false, now: Date = .now) async {
        #if DEBUG
        // Screenshot set: every project reads as live, nothing is fetched.
        if StoreDemo.isOn {
            for p in projects { status[p.id] = .live(now.addingTimeInterval(-120)) }
            return
        }
        #endif
        // A poll is running: a refresh the user asked for waits for it instead of being dropped.
        if force { while isRefreshing { try? await Task.sleep(for: .milliseconds(150)) } }
        guard !isRefreshing else { return }
        if !force, let last = lastRefresh, now.timeIntervalSince(last) < Self.minGap { return }
        isRefreshing = true
        defer { isRefreshing = false }
        // Integrations answer from a 15-minute cache during polls; asked for, they're asked again.
        if force { await IntegrationCache.shared.expire(olderThan: 60) }

        let due = projects.filter { p in
            guard p.phase(on: now) == .building || p.phase(on: now) == .observing else { return false }
            return force || (nextAttempt[p.id].map { $0 <= now } ?? true)
        }
        let jobs = due.compactMap { p -> Job? in
            let c = clientProvider(p)
            // Sample numbers can be switched off in Configuration.
            if c.isSample && !AppSettings.sampleData {
                latest[p.id] = nil
                status[p.id] = nil
                return nil
            }
            // Real numbers from here on: clear out the sample ones first, so the real history backfills too.
            if !c.isSample { dropSampleSnapshots(of: p, context: context) }
            return Job(id: p.id, client: c.client, isSample: c.isSample, since: p.latestSnapshot?.date)
        }

        let results = await withTaskGroup(of: (UUID, Bool, Result<MetricsPayload, MetricsError>).self) { group in
            for job in jobs {
                group.addTask {
                    do { return (job.id, job.isSample, .success(try await job.client.fetch(since: job.since))) }
                    catch let e as MetricsError { return (job.id, job.isSample, .failure(e)) }
                    catch { return (job.id, job.isSample, .failure(.offline(error.localizedDescription))) }
                }
            }
            var out: [(UUID, Bool, Result<MetricsPayload, MetricsError>)] = []
            for await r in group { out.append(r) }
            return out
        }

        for (id, isSample, result) in results {
            guard let project = due.first(where: { $0.id == id }) else { continue }
            switch result {
            case .success(let payload):
                latest[id] = payload
                failures[id] = 0
                nextAttempt[id] = nil
                status[id] = isSample ? .sample : .live(now)
                store(payload, in: project, context: context)
                if let goals = payload.goals { GoalEngine.syncAPI(goals, project: project, context: context) }
            case .failure(let error):
                let n = (failures[id] ?? 0) + 1
                failures[id] = n
                let delay = error.retryAfter ?? min(30 * pow(2, Double(n - 1)), Self.maxBackoff)
                let retryAt = now.addingTimeInterval(delay)
                nextAttempt[id] = retryAt
                status[id] = .failing(error.localizedDescription, retryAt: retryAt)
            }
        }
        lastRefresh = now
        try? context.save()
    }

    /// Forget everything in memory (used by "Delete all data").
    func reset() {
        latest = [:]; status = [:]; failures = [:]; nextAttempt = [:]; lastRefresh = nil
    }

    func store(_ payload: MetricsPayload, in project: Project, context: ModelContext) {
        let existing = project.snapshots ?? []
        var known = Set(existing.map { Int($0.date.timeIntervalSince1970 / 60) })
        // Only points up to now count: an API that dates today's history point at 23:59 would otherwise hold
        // back every live point until tomorrow.
        var newest = existing.map(\.date).filter { $0 <= payload.asOf }.max()

        // Backfill history the server provides (deduplicated per minute).
        for point in (payload.history ?? []).sorted(by: { $0.asOf < $1.asOf }) {
            let minute = Int(point.asOf.timeIntervalSince1970 / 60)
            guard !known.contains(minute) else { continue }
            known.insert(minute)
            insert(MetricSnapshot(date: point.asOf, visits: point.value(.visits), socialViews: point.value(.socialViews),
                                  revenue: point.value(.revenue), extras: point.metrics.extras), into: project, context: context)
            if point.asOf <= payload.asOf { newest = max(newest ?? point.asOf, point.asOf) }
        }

        // Throttle stored live points so the synced history stays small.
        if let newest, payload.asOf.timeIntervalSince(newest) < Self.historyStoreGap { return }
        guard !known.contains(Int(payload.asOf.timeIntervalSince1970 / 60)) else { return }
        insert(MetricSnapshot(date: payload.asOf, visits: payload.value(.visits), socialViews: payload.value(.socialViews),
                              revenue: payload.value(.revenue), extras: payload.extras), into: project, context: context)
    }

    private func insert(_ s: MetricSnapshot, into project: Project, context: ModelContext) {
        context.insert(s)
        s.project = project
    }

    /// Latest known numbers for a project: live poll first, then last stored snapshot.
    func current(for project: Project) -> (visits: Double, social: Double, revenue: Double)? {
        if let p = latest[project.id] { return (p.value(.visits), p.value(.socialViews), p.value(.revenue)) }
        if let s = project.latestSnapshot { return (s.visits, s.socialViews, s.revenue) }
        return nil
    }

    func value(_ key: MetricKey, for project: Project) -> Double? {
        guard let c = current(for: project) else { return nil }
        switch key {
        case .visits: return c.visits
        case .socialViews: return c.social
        case .revenue: return c.revenue
        }
    }

    func extras(for project: Project) -> [(key: String, value: Double)] {
        let dict = latest[project.id]?.extras ?? project.latestSnapshot?.extras ?? [:]
        return dict.sorted { $0.key < $1.key }.map { ($0.key, $0.value) }
    }

    // MARK: Background

    static func scheduleBackgroundRefresh() {
        #if canImport(BackgroundTasks) && os(iOS)
        let req = BGAppRefreshTaskRequest(identifier: backgroundTaskID)
        req.earliestBeginDate = Date(timeIntervalSinceNow: 15 * 60)
        try? BGTaskScheduler.shared.submit(req)
        #endif
    }

    @MainActor
    static func runBackground(container: ModelContainer) async {
        let context = ModelContext(container)
        let projects = (try? context.fetch(FetchDescriptor<Project>())) ?? []
        let refresher = DataRefresher()
        await refresher.refresh(projects: projects, context: context, force: true)
        // Metric targets reached in the background still pay out and notify.
        if let profile = try? context.fetch(FetchDescriptor<Profile>()).first, profile.onboarded {
            GoalEngine.afterRefresh(projects: projects, profile: profile, refresher: refresher, celebration: nil, context: context)
        }
        scheduleBackgroundRefresh()
    }
}
