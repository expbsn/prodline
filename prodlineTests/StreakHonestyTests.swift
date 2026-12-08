import Foundation
import SwiftData
import Testing
@testable import prodline

/// The sprout grows only on days the user did something: not when a number reaches a target, a synced goal
/// shows up already done, or a checkpoint completes because its last goal did.
@MainActor
@Suite("Streak counts only what the user did")
struct StreakHonestyTests {
    private func setup() throws -> (ModelContext, Profile, Project, Milestone) {
        let ctx = try makeContext()
        let profile = Profile()
        ctx.insert(profile)
        let p = Project(name: "P", accentHex: 0, startDate: Date.now.adding(days: -10), buildDays: 14, observeDays: 28)
        ctx.insert(p)
        let m = Milestone(title: "M", dueDate: Date.now.adding(days: 3))
        ctx.insert(m); m.project = p
        return (ctx, profile, p, m)
    }

    @Test func aNumberReachingItsTargetDoesntLightTheStreak() throws {
        let (ctx, profile, p, m) = try setup()
        let g = Goal(title: "Reach 100 visitors", source: .api)
        g.metricKey = "visits"; g.target = 100
        ctx.insert(g); g.milestone = m
        g.setDone(true)                                    // what evaluateMetricGoals does when visits pass 100
        GoalEngine.autoComplete(projects: [p], profile: profile, celebration: nil)
        #expect(m.isDone)
        Streak.update(profile, projects: [p])
        #expect(!Streak.isActiveToday(profile))
        #expect(profile.streak == 0)
        #expect(Momentum.make(project: p).activeDays == 0)
    }

    @Test func aCheckpointCountsOnItsGoalsDaysNotWhenItCompletes() throws {
        let (ctx, profile, p, m) = try setup()
        GoalEngine.addGoals(["Ship the form"], source: .manual, to: m, context: ctx)
        let yesterday = Date.now.adding(days: -1)
        m.sortedGoals[0].setDone(true, at: yesterday)
        // The app wasn't opened yesterday: the checkpoint completes today, on the next launch.
        GoalEngine.autoComplete(projects: [p], profile: profile, celebration: nil)
        Streak.update(profile, projects: [p])
        #expect(!Streak.isActiveToday(profile))
        #expect(profile.streak == 1)                      // yesterday still counts
    }

    @Test func aCheckpointWithoutGoalsCountsWhenMarkedDone() throws {
        let (_, profile, p, m) = try setup()
        ScheduleEngine.complete(m, profile: profile, celebration: nil)
        Streak.update(profile, projects: [p])
        #expect(Streak.isActiveToday(profile))
    }

    @Test func syncedGoalsUseTheSourcesTimeAndNeverTodayForOldNews() throws {
        let (ctx, profile, p, m) = try setup()
        _ = m
        let lastPush = Date.now.adding(days: -2)
        // Already done when it first arrives, with no time given: no day gets it.
        GoalEngine.syncAPI([.init(id: "a", title: "Old news", checkpoint: 1, done: true)], project: p, context: ctx)
        Streak.update(profile, projects: [p])
        #expect(profile.streak == 0)

        // prodline.json: a goal that flips to done counts on the day of the push that changed the file.
        let p2 = Project(name: "Q", accentHex: 0, startDate: Date.now.adding(days: -10), buildDays: 14, observeDays: 28)
        ctx.insert(p2)
        let m2 = Milestone(title: "M", dueDate: Date.now.adding(days: 3))
        ctx.insert(m2); m2.project = p2
        GoalEngine.syncPlanFile([.init(id: "f", title: "Plan goal", checkpoint: 1, done: false)], project: p2, context: ctx)
        GoalEngine.syncPlanFile([.init(id: "f", title: "Plan goal", checkpoint: 1, done: true)], project: p2, context: ctx,
                                changedAt: lastPush)
        let g = try #require(m2.goals?.first)
        #expect(g.isDone)
        #expect(g.doneAt.map { Calendar.current.isDate($0, inSameDayAs: lastPush) } == true)
        Streak.update(profile, projects: [p2])
        #expect(!Streak.isActiveToday(profile))

        // An API goal that flips with its own doneAt uses that time.
        GoalEngine.syncAPI([.init(id: "b", title: "New", checkpoint: 1, done: false)], project: p, context: ctx)
        GoalEngine.syncAPI([.init(id: "b", title: "New", checkpoint: 1, done: true, doneAt: lastPush)], project: p, context: ctx)
        let b = try #require(p.sortedMilestones.flatMap { $0.goals ?? [] }.first { $0.externalID == "api:b" })
        #expect(b.doneAt == lastPush)
    }

    @Test func reachedTargetsAreAnnouncedAsReached() {
        let g = Goal(title: "Reach 100 visitors", source: .api)
        g.metricKey = "visits"
        #expect(g.isOutcome)
        #expect(!Goal(title: "Ship it", source: .github).isOutcome)
    }
}
