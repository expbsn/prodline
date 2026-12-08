import SwiftUI

enum ProbeState: Equatable {
    case idle
    case running
    case ok(latencyMs: Int, metrics: [MetricsPayload.Metric], historyPoints: Int)
    case failed(String)
}

enum ConnectionProbe {
    static func run(endpoint: String, apiKey: String) async -> ProbeState {
        guard let url = URL(string: endpoint.trimmingCharacters(in: .whitespaces)),
              url.scheme?.hasPrefix("http") == true, url.host() != nil else {
            return .failed(MetricsError.invalidURL.localizedDescription)
        }
        let client = RESTMetricsClient(url: url, apiKey: apiKey.trimmingCharacters(in: .whitespaces))
        let start = Date()
        do {
            let payload = try await client.fetch(since: nil)
            let ms = Int(Date().timeIntervalSince(start) * 1000)
            return .ok(latencyMs: ms, metrics: payload.metrics, historyPoints: payload.history?.count ?? 0)
        } catch {
            return .failed(error.localizedDescription)
        }
    }
}

/// Endpoint + key fields with a test button and a readable result.
struct ConnectionFields: View {
    @Binding var endpoint: String
    @Binding var apiKey: String
    @Binding var probe: ProbeState
    /// The linked repo (if any), so the GitHub feed URL can be filled in with one tap.
    var repo: String = ""
    @Environment(\.accent) private var accent
    @FocusState private var focus: Field?
    @State private var showSpec = false
    private enum Field { case url, key }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 8) {
                Text("Endpoint").eyebrow()
                TextField("", text: $endpoint, prompt: Text(verbatim: "https://yourapp.com/api/prodline").foregroundStyle(Theme.tertiary))
                    .textInputAutocapitalization(.never).autocorrectionDisabled().keyboardType(.URL)
                    .focused($focus, equals: .url)
                    .inputField(focused: focus == .url)
            }
            VStack(alignment: .leading, spacing: 8) {
                Text("API key").eyebrow()
                SecureField("", text: $apiKey, prompt: Text("Paste the key (optional for public endpoints)").foregroundStyle(Theme.tertiary))
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
                    .focused($focus, equals: .key)
                    .inputField(focused: focus == .key)
                Label("Stored in your Keychain, never in iCloud data.", systemImage: "lock.fill")
                    .font(.ui(12)).foregroundStyle(Theme.secondary)
            }

            Button {
                focus = nil
                probe = .running
                Task {
                    let result = await ConnectionProbe.run(endpoint: endpoint, apiKey: apiKey)
                    withAnimation(.spring(response: 0.4, dampingFraction: 0.8)) { probe = result }
                    if case .ok = result { Haptics.success() } else { Haptics.warning() }
                }
            } label: {
                HStack(spacing: 8) {
                    if probe == .running { ProgressView().tint(Theme.ink) }
                    Text(probe == .running ? "Testing" : "Test connection")
                }
            }
            .buttonStyle(.chunky(.neutral, height: 50))
            .disabled(endpoint.isEmpty || probe == .running)

            ProbeResultView(probe: probe)

            Button {
                Haptics.soft()
                showSpec.toggle()
            } label: {
                HStack {
                    Text("What should my endpoint return?").font(.ui(15, .semibold))
                    Spacer()
                    Image(systemName: "chevron.down").rotationEffect(.degrees(showSpec ? 180 : 0))
                }
                .foregroundStyle(Theme.ink)
            }
            .buttonStyle(.plain)
            .padding(.top, 4)

            if showSpec { APISpecView() }

            GuideDisclosure(title: "Use GitHub as the endpoint") {
                GitHubFeedGuideView(repo: repo, endpoint: $endpoint, apiKey: $apiKey, probe: $probe)
            }
            GuideDisclosure(title: "How do I send goals?") { GoalsGuideView() }
        }
    }
}

/// No server? A GitHub Action builds the metrics from the repo and publishes them as a file.
struct GitHubFeedGuideView: View {
    let repo: String
    @Binding var endpoint: String
    @Binding var apiKey: String
    @Binding var probe: ProbeState
    @State private var copied = false

    static let workflow = #"""
# Prodline metrics feed for any GitHub repo: commits, stars, forks, open issues, goals from
# prodline.json and (optional) page views, published as a file the Prodline app reads.
#
# 1. Save this file as .github/workflows/prodline-metrics.yml in your repo and push.
# 2. In Prodline, set the project's endpoint to
#      https://raw.githubusercontent.com/<owner>/<repo>/metrics/metrics.json
#    and leave the API key empty. (Public repos only: raw files of private repos need a login.)
# 3. Optional page views: add a repository secret METRICS_TOKEN with a fine-grained token that can
#    read this repo's Administration (traffic) data.
name: Prodline metrics

on:
  push:
    branches-ignore: [metrics]
  schedule:
    - cron: "17 */6 * * *"
  workflow_dispatch:

permissions:
  contents: write

concurrency:
  group: prodline-metrics
  cancel-in-progress: true

jobs:
  publish:
    runs-on: ubuntu-latest
    steps:
      - uses: actions/checkout@v4
        with:
          fetch-depth: 0

      - name: Build metrics.json
        env:
          REPO: ${{ github.repository }}
          GITHUB_TOKEN: ${{ secrets.GITHUB_TOKEN }}
          TRAFFIC_TOKEN: ${{ secrets.METRICS_TOKEN }}
        run: |
          git fetch origin metrics || true
          git show origin/metrics:metrics.json > /tmp/previous.json 2>/dev/null || echo '{}' > /tmp/previous.json
          curl -fsSL https://raw.githubusercontent.com/expbsn/prodline/main/tools/prodline_metrics.py -o /tmp/prodline_metrics.py
          python3 /tmp/prodline_metrics.py --previous /tmp/previous.json --out /tmp/metrics.json

      - name: Publish to the metrics branch
        run: |
          git config user.name "prodline-metrics"
          git config user.email "41898282+github-actions[bot]@users.noreply.github.com"
          git checkout --orphan metrics-publish
          git rm -rf --quiet .
          cp /tmp/metrics.json metrics.json
          git add metrics.json
          git commit --quiet -m "Metrics $(date -u +%Y-%m-%dT%H:%MZ)"
          git push --force origin HEAD:metrics
"""#

    static func feedURL(for ref: GitHubRepoRef) -> String {
        "https://raw.githubusercontent.com/\(ref.owner)/\(ref.name)/metrics/metrics.json"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("No server needed: a GitHub Action reads your repo every push and every 6 hours and publishes the numbers as a file Prodline polls. Works for public repos.")
                .font(.ui(14)).foregroundStyle(Theme.secondary)
                .fixedSize(horizontal: false, vertical: true)
            step(1, "Add the workflow",
                 "Save it as `.github/workflows/prodline-metrics.yml` in your repo and push. Or paste it into Claude Code and ask it to add the file.")
            Button {
                UIPasteboard.general.string = Self.workflow
                Haptics.success()
                copied = true
            } label: {
                Label(copied ? "Copied" : "Copy workflow", systemImage: copied ? "checkmark" : "doc.on.doc")
                    .font(.ui(14, .semibold))
            }
            .buttonStyle(.plain)
            .foregroundStyle(Theme.ink)
            .padding(.leading, 34)
            step(2, "Let it run once",
                 "GitHub → your repo → Actions → “Prodline metrics”. It creates a `metrics` branch with `metrics.json`.")
            step(3, "Use it as the endpoint",
                 "`https://raw.githubusercontent.com/<owner>/<repo>/metrics/metrics.json`, with no API key.")
            if let ref = GitHubRepoRef(repo) {
                Button {
                    endpoint = Self.feedURL(for: ref)
                    apiKey = ""
                    probe = .idle
                    Haptics.success()
                } label: {
                    Label("Use \(ref.slug)", systemImage: "arrow.down.doc")
                        .font(.ui(14, .semibold))
                }
                .buttonStyle(.plain)
                .foregroundStyle(Theme.ink)
                .padding(.leading, 34)
            }
            step(4, "Optional: page views",
                 "Add a repository secret `METRICS_TOKEN`: a fine-grained token for this repo with **Administration: Read**. Then visits show up too.")
            Text("Reports commits (Momentum while building), GitHub stars, forks, open issues, goals done and open from prodline.json, and revenue (0). Linking the repo below counts commits as well; the feed adds the rest and keeps 30 days of history.")
                .font(.ui(13)).foregroundStyle(Theme.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func step(_ n: Int, _ title: String, _ text: String) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Text("\(n)").font(.ui(13, .bold)).foregroundStyle(Theme.ink)
                .frame(width: 22, height: 22)
                .background(Circle().fill(Theme.inset))
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.ui(15, .semibold)).foregroundStyle(Theme.ink)
                Text(LocalizedStringKey(text)).font(.ui(14)).foregroundStyle(Theme.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

struct ProbeResultView: View {
    let probe: ProbeState

    var body: some View {
        switch probe {
        case .idle, .running:
            EmptyView()
        case .failed(let msg):
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Theme.danger)
                Text(msg).font(.ui(14, .medium)).foregroundStyle(Theme.ink)
            }
            .card(padding: 14, radius: 18)
        case let .ok(latency, metrics, history):
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 8) {
                    Image(systemName: "checkmark.seal.fill").foregroundStyle(Theme.success)
                    Text("Connected · \(latency) ms").font(.ui(15, .semibold)).foregroundStyle(Theme.ink)
                    Spacer()
                    Text("\(history) history pts").eyebrow(size: 10)
                }
                ForEach(metrics, id: \.key) { m in
                    HStack {
                        Text(m.key).font(.system(size: 14, weight: .medium, design: .monospaced)).foregroundStyle(Theme.secondary)
                        Spacer()
                        Text(m.key == "revenue" ? MetricKey.money(m.value) : MetricKey.count(m.value))
                            .font(.ui(15, .semibold)).foregroundStyle(Theme.ink)
                    }
                }
            }
            .card(padding: 14, radius: 18)
        }
    }
}

struct APISpecView: View {
    static let example = """
    GET <endpoint>?since=<ISO8601>
    Authorization: Bearer <api key>

    {
      "schemaVersion": 1,
      "asOf": "2026-10-04T12:00:00Z",
      "metrics": [
        { "key": "visits", "value": 1234 },
        { "key": "social_views", "value": 560 },
        { "key": "revenue", "value": 56.7, "unit": "USD" },
        { "key": "signups", "value": 42 }
      ],
      "history": [
        { "asOf": "2026-10-04T11:00:00Z",
          "metrics": [ { "key": "visits", "value": 1180 } ] }
      ]
    }
    """

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Values are running totals. `history` is optional and only needs points newer than `since`. Any extra metric keys show up as custom metrics.")
                .font(.ui(13)).foregroundStyle(Theme.secondary)
            ScrollView(.horizontal, showsIndicators: false) {
                Text(Self.example)
                    .font(.system(size: 12, design: .monospaced))
                    .foregroundStyle(Theme.ink)
                    .padding(14)
            }
            .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Theme.inset))
            Button {
                UIPasteboard.general.string = Self.example
                Haptics.success()
            } label: {
                Label("Copy example", systemImage: "doc.on.doc").font(.ui(14, .semibold))
            }
            .buttonStyle(.plain)
            .foregroundStyle(Theme.ink)
        }
        .card(padding: 14, radius: 18)
    }
}

// MARK: - GitHub

/// Copies a README badge for the repo: its goal progress from prodline.json ("18/24 goals"), drawn by the relay
/// and linking to Prodline. Public repos only: the relay reads the file without a token.
struct ReadmeBadgeButton: View {
    let ref: GitHubRepoRef
    @State private var copied = false

    static func markdown(_ ref: GitHubRepoRef) -> String {
        "[![Prodline](\(AppSettings.defaultRelayURL)/badge/\(ref.owner)/\(ref.name).svg)](https://prodline.build/?ref=badge)"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Button {
                UIPasteboard.general.string = Self.markdown(ref)
                Haptics.select()
                withAnimation(.snappy) { copied = true }
            } label: {
                Label(copied ? "Copied: paste it into your README" : "Copy README badge",
                      systemImage: copied ? "checkmark" : "doc.on.doc")
                    .font(.ui(13, .semibold)).foregroundStyle(Theme.ink)
            }
            .buttonStyle(.plain)
            Text("Shows the plan's progress, like “18/24 goals”, on the repo's page. Public repos only.")
                .font(.ui(12)).foregroundStyle(Theme.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

enum RepoCheck: Equatable {
    case idle, running
    case ok(GitHubSnapshot)
    case failed(String)
}

/// Repo + optional token. Linking a repo personalizes goals (issues), AI suggestions (README) and nudges (commits).
struct GitHubFields: View {
    @Binding var repo: String
    @Binding var token: String
    @Binding var check: RepoCheck
    @FocusState private var focus: Field?
    private enum Field { case repo, token }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("GitHub repo").eyebrow()
                    Spacer()
                    Text("Optional").font(.ui(12)).foregroundStyle(Theme.tertiary)
                }
                TextField("", text: $repo, prompt: Text(verbatim: "owner/repo").foregroundStyle(Theme.tertiary))
                    .textInputAutocapitalization(.never).autocorrectionDisabled().keyboardType(.URL)
                    .focused($focus, equals: .repo)
                    .inputField(focused: focus == .repo)
                SecureField("", text: $token, prompt: Text("Token (private repos, faster updates)").foregroundStyle(Theme.tertiary))
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
                    .focused($focus, equals: .token)
                    .inputField(focused: focus == .token)
                Text("The repo's prodline.json becomes the project's plan, and commits count toward Momentum.")
                    .font(.ui(12)).foregroundStyle(Theme.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                GuideDisclosure(title: "How does linking GitHub work?") { GitHubGuideView() }
                    .padding(.top, 4)
            }

            if !repo.trimmingCharacters(in: .whitespaces).isEmpty {
                Button {
                    focus = nil
                    run()
                } label: {
                    HStack(spacing: 8) {
                        if check == .running { ProgressView().tint(Theme.ink) }
                        Text(check == .running ? "Checking" : "Check repo")
                    }
                }
                .buttonStyle(.chunky(.neutral, height: 50))
                .disabled(check == .running)
            }

            switch check {
            case .idle, .running: EmptyView()
            case .failed(let msg):
                HStack(alignment: .top, spacing: 10) {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Theme.danger)
                    Text(msg).font(.ui(14, .medium)).foregroundStyle(Theme.ink)
                }
                .card(padding: 14, radius: 18)
            case .ok(let snap):
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 8) {
                        Image(systemName: "checkmark.seal.fill").foregroundStyle(Theme.success)
                        Text(GitHubRepoRef(repo)?.slug ?? repo).font(.ui(15, .semibold)).foregroundStyle(Theme.ink)
                    }
                    if !snap.description.isEmpty {
                        Text(snap.description).font(.ui(14)).foregroundStyle(Theme.secondary)
                    }
                    let planned = snap.issues.filter(\.isPlanned)
                    Text("\(planned.count) planned issue\(planned.count == 1 ? "" : "s") · \(snap.milestones.count) milestone\(snap.milestones.count == 1 ? "" : "s")" +
                         (snap.lastCommit.map { " · last commit \($0.formatted(.relative(presentation: .named)))" } ?? ""))
                        .font(.ui(13)).foregroundStyle(Theme.secondary)
                    if let plan = snap.planFile {
                        Label("prodline.json · \(plan.goals.count) goal\(plan.goals.count == 1 ? "" : "s")", systemImage: "doc.text")
                            .font(.ui(13, .medium)).foregroundStyle(Theme.ink)
                        if let ref = GitHubRepoRef(repo) { ReadmeBadgeButton(ref: ref).padding(.top, 4) }
                    } else if let err = snap.planFileError {
                        Label(err, systemImage: "exclamationmark.triangle.fill")
                            .font(.ui(13, .medium)).foregroundStyle(Theme.danger)
                    } else {
                        Label("No prodline.json in the repo root", systemImage: "doc")
                            .font(.ui(13)).foregroundStyle(Theme.tertiary)
                    }
                }
                .card(padding: 14, radius: 18)
            }
        }
        .onChange(of: repo) { check = .idle }
    }

    private func run() {
        guard let ref = GitHubRepoRef(repo) else { check = .failed(GitHubError.badRepo.localizedDescription); return }
        check = .running
        let client = GitHubClient(repo: ref, token: token.isEmpty ? nil : token, base: GitHubService.base(for: ref))
        Task {
            do {
                let snap = try await client.fetch()
                withAnimation(.spring(response: 0.4, dampingFraction: 0.8)) { check = .ok(snap) }
                Haptics.success()
            } catch {
                withAnimation { check = .failed(error.localizedDescription) }
                Haptics.warning()
            }
        }
    }
}

// MARK: - Goals guide

/// Expandable "how does this work" row, same look as the endpoint spec.
struct GuideDisclosure<Content: View>: View {
    let title: String
    @ViewBuilder var content: Content
    @State private var open = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Button {
                Haptics.soft()
                open.toggle()
            } label: {
                HStack {
                    Text(title).font(.ui(15, .semibold))
                    Spacer()
                    Image(systemName: "chevron.down").rotationEffect(.degrees(open ? 180 : 0))
                }
                .foregroundStyle(Theme.ink)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            if open { content }
        }
    }
}

/// Linking a GitHub repo: what to enter, the optional token, what syncs and how fast.
struct GitHubGuideView: View {
    private static let tokenURL = URL(string: "https://github.com/settings/personal-access-tokens/new")!

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            item("link", "What to enter",
                 "`owner/repo` or the repo's github.com link. Public repos work without anything else.")
            item("key.fill", "Token (optional)",
                 "Needed for private repos, and makes updates faster. Create a **fine-grained token**: Repository access → *Only select repositories* → this repo; Repository permissions → set **Contents** and **Issues** to *Read-only* (Contents is what lets Prodline read prodline.json; Metadata is added automatically). Nothing can be written with it. It's stored in this iPhone's Keychain, never in iCloud data.")
            Link(destination: Self.tokenURL) {
                Label("Create a token on GitHub", systemImage: "arrow.up.right.square")
                    .font(.ui(14, .semibold))
            }
            .foregroundStyle(Theme.ink)
            .padding(.leading, 34)
            item("arrow.triangle.2.circlepath", "What syncs",
                 "• **prodline.json** in the repo root is the whole plan: its checkpoints and goals, ticked as you commit.\n• Without it: issues in a GitHub milestone or labeled “prodline” become goals; closing one ticks it.\n• **Commits** feed Momentum (commits per day, active days) while building.\n• The last commit drives the “gone quiet” nudge; the README guides suggestions.")
            item("clock", "How fast",
                 "The app checks for new commits every ~25 s with a token and every ~2 min without, and reads everything again every 10 min (Me → Configuration). Without a token GitHub allows 60 requests an hour, shared by every device on your network.")
            item("exclamationmark.triangle", "If it doesn't work",
                 "“Repo not found”: it's private (add a token) or the name is off. “Rate limited”: add a token, or wait up to an hour. A prodline.json with a typo is reported, and the last good plan stays until it's fixed.")
        }
    }

    private func item(_ symbol: String, _ title: String, _ text: String) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: symbol)
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(Theme.ink)
                .frame(width: 22, height: 22)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.ui(15, .semibold)).foregroundStyle(Theme.ink)
                Text(LocalizedStringKey(text)).font(.ui(14)).foregroundStyle(Theme.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

/// Everything about where checkpoint goals come from and how they complete.
struct GoalsGuideView: View {
    static let planFileExample = """
    {
      "version": 1,
      "stages": [
        { "id": "build", "name": "Build", "days": 14 },
        { "id": "beta", "name": "Beta", "days": 7 },
        { "id": "observe", "name": "Observe", "days": 21,
          "decides": true }
      ],
      "checkpoints": [
        { "stage": "build", "day": 5, "title": "Accounts" },
        { "stage": "build", "title": "Ship it" },
        { "stage": "beta", "day": 3, "title": "TestFlight" }
      ],
      "goals": [
        { "id": "auth", "title": "Sign in with Apple",
          "stage": "build", "day": 2, "done": true },
        { "id": "paywall", "title": "Paywall live",
          "stage": "build", "day": 10 },
        { "id": "beta-invites", "title": "Invite 20 testers",
          "stage": "beta", "day": 3 }
      ]
    }
    """

    /// Paste into Claude Code (or a CLAUDE.md) so the agent keeps the plan current while it works.
    static let agentInstructions = """
    Keep a prodline.json file in the repository root. It is this project's plan in the Prodline app: the app shows exactly its checkpoints and goals, nothing else, and ticks goals off as they change here.

    Format: {"version": 1, "stages": [{"id": "build", "name": "Build", "days": 14}, {"id": "observe", "name": "Observe", "days": 21, "decides": true}], "checkpoints": [{"stage": "build", "day": 3, "title": "Accounts"}], "goals": [{"id": "...", "title": "...", "stage": "build", "day": 2, "done": false}]}
    - "stages" (optional) replace the project's stages in the app: name, planned length in days, and "decides": true for a stage that ends with the keep/pivot/kill call. Keep stage ids stable. Moving on to the next stage is confirmed in the app; never mark stages done here.
    - "stage" + "day" places a checkpoint or goal on that day of the stage (day 1 = the stage's first day), so it moves with the stage when an earlier one runs over. A checkpoint with a stage and no day sits on the stage's last day. "day" without a stage counts from the project's start. A goal lands on the first checkpoint on or after its day.
    - 1–4 goals per checkpoint. Titles are short, concrete and start with a verb ("Add Stripe checkout"), never vague activities.
    - Keep ids stable and lowercase-with-dashes. Never reuse an id for a different goal.
    - When you finish the work for a goal, set "done": true in the same commit. Never delete goals that are done.
    - If the plan changes, update titles or move goals to another day instead of piling up new ones.
    - Optional: "metric": {"key": "signups", "target": 500} for goals that are reached by a number instead of by code.
    """

    static let example = """
    "goals": [
      { "id": "onboarding",
        "title": "Onboarding flow live",
        "checkpoint": 3,
        "done": false },
      { "id": "launch-post",
        "title": "Launch post published",
        "due": "2026-10-08T00:00:00Z" },
      { "id": "signups-500",
        "title": "500 signups",
        "checkpoint": 4,
        "metric": { "key": "signups", "target": 500 } }
    ]
    """

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            item("checkmark.circle", "Goals complete checkpoints",
                 "Each checkpoint can hold a few concrete goals. When all are done, the checkpoint completes itself, with XP and streak as if you'd finished it yourself. Checkpoints without goals are ticked by hand.")

            item("bolt.fill", "From your API",
                 "Add a `goals` list to the same JSON your endpoint returns. `checkpoint` is the position in the project's deadlines (checkpoints, then Ship it, then Traction review). Use `due` instead to place it by date. `done: true` ticks it. A `metric` target ticks itself when the number gets there. Goals you remove from the list disappear unless already done.")
            VStack(alignment: .leading, spacing: 8) {
                ScrollView(.horizontal, showsIndicators: false) {
                    Text(Self.example)
                        .font(.system(size: 12, design: .monospaced))
                        .foregroundStyle(Theme.ink)
                        .padding(14)
                }
                .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Theme.inset))
                Button {
                    UIPasteboard.general.string = Self.example
                    Haptics.success()
                } label: {
                    Label("Copy example", systemImage: "doc.on.doc").font(.ui(14, .semibold))
                }
                .buttonStyle(.plain)
                .foregroundStyle(Theme.ink)
            }
            .padding(.leading, 34)

            item("doc.text", "From prodline.json in your repo",
                 "Link the repo and add a `prodline.json` file at its root with the same goals list, and optionally the project's `stages`. Place checkpoints and goals by `stage` and `day`, so they move with their stage. Prodline reads it every 10 minutes. It's the easiest way to let Claude Code (or any coding agent) plan your project and tick goals off as it ships them.")
            VStack(alignment: .leading, spacing: 8) {
                ScrollView(.horizontal, showsIndicators: false) {
                    Text(Self.planFileExample)
                        .font(.system(size: 12, design: .monospaced))
                        .foregroundStyle(Theme.ink)
                        .padding(14)
                }
                .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Theme.inset))
                HStack(spacing: 18) {
                    Button {
                        UIPasteboard.general.string = Self.planFileExample
                        Haptics.success()
                    } label: {
                        Label("Copy file", systemImage: "doc.on.doc").font(.ui(14, .semibold))
                    }
                    Button {
                        UIPasteboard.general.string = Self.agentInstructions
                        Haptics.success()
                    } label: {
                        Label("Copy prompt", systemImage: "sparkles").font(.ui(14, .semibold))
                    }
                }
                .buttonStyle(.plain)
                .foregroundStyle(Theme.ink)
                Text("Paste the prompt into Claude Code, or into the repo's CLAUDE.md so it keeps the plan current on its own.")
                    .font(.ui(12)).foregroundStyle(Theme.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.leading, 34)

            item("chevron.left.forwardslash.chevron.right", "From GitHub issues",
                 "Put issues in a GitHub milestone, or label them “prodline”. A milestone with a due date lands on the first checkpoint on or after it; without a date, your first milestone maps to checkpoint 1, the second to checkpoint 2, and so on. Closing the issue ticks the goal. Pull requests are ignored.")

            item("sparkles", "Suggestions",
                 "With Apple Intelligence, Prodline drafts goals on your \(ThisDevice.name) from the description, README and open issues. Nothing leaves the device. Goals from your API or GitHub replace suggestions on the same checkpoint.")

            item("chart.line.uptrend.xyaxis", "Traction targets",
                 "After launch, the traction review gets stretch targets for visits and revenue based on last week's pace. They tick themselves.")
        }
        .card(padding: 16, radius: 18)
    }

    private func item(_ symbol: String, _ title: String, _ text: String) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: symbol)
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(Theme.ink)
                .frame(width: 22, height: 22)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.ui(15, .semibold)).foregroundStyle(Theme.ink)
                Text(LocalizedStringKey(text)).font(.ui(14)).foregroundStyle(Theme.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

/// Instant updates for a linked repo: the webhook address and secret to paste into GitHub, step by step.
struct InstantUpdatesSection: View {
    let project: Project
    let repo: String
    @State private var copied: String?

    var body: some View {
        let hook = Relay.hook(for: project)
        VStack(alignment: .leading, spacing: 14) {
            Text("Push to \(repo) and goals tick within seconds, even with the app closed. Add this webhook to the repo once.")
                .font(.ui(15)).foregroundStyle(Theme.secondary)
                .fixedSize(horizontal: false, vertical: true)
            VStack(alignment: .leading, spacing: 10) {
                step(1, "On GitHub open \(repo) → Settings → Webhooks → Add webhook.")
                step(2, "Paste the payload URL and the secret below. Content type: application/json.")
                step(3, "Leave \"Just the push event\" selected and click Add webhook. GitHub sends a test ping right away.")
            }
            .card(padding: 16, radius: 20)
            if let url = Relay.webhookURL(hook) {
                copyRow("Payload URL", url.absoluteString)
            }
            copyRow("Secret", hook.secret)
            if let url = URL(string: "https://github.com/\(repo)/settings/hooks/new") {
                VStack(alignment: .leading, spacing: 4) {
                    Link(destination: url) {
                        Label("Open the repo's webhook settings", systemImage: "arrow.up.right.square")
                            .font(.ui(15, .semibold)).foregroundStyle(Theme.ink)
                    }
                    // GitHub answers settings pages with a 404 unless you're signed in as a repo admin.
                    Text("Shows a 404 until you're signed in to GitHub with admin access to the repo.")
                        .font(.ui(12)).foregroundStyle(Theme.secondary)
                }
            }
        }
    }

    private func step(_ n: Int, _ text: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Text("\(n)").font(.ui(12, .bold)).foregroundStyle(Theme.secondary)
                .frame(width: 22, height: 22)
                .background(Circle().fill(Theme.inset))
            Text(text).font(.ui(14)).foregroundStyle(Theme.ink).fixedSize(horizontal: false, vertical: true)
        }
    }

    private func copyRow(_ label: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(label).eyebrow()
            Button {
                UIPasteboard.general.string = value
                Haptics.success()
                withAnimation(.snappy) { copied = label }
            } label: {
                HStack(spacing: 10) {
                    Text(value).font(.system(size: 13, design: .monospaced)).foregroundStyle(Theme.ink)
                        .lineLimit(1).truncationMode(.middle)
                    Spacer(minLength: 0)
                    Image(systemName: copied == label ? "checkmark" : "doc.on.doc")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(copied == label ? Theme.success : Theme.secondary)
                        .contentTransition(.symbolEffect(.replace))
                }
                .inputField()
            }
            .buttonStyle(.plain)
        }
    }
}
