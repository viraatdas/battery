import BatteryCore
import Combine
import Foundation

/// The window the popover is currently showing.
enum WindowChoice: String, CaseIterable, Identifiable, Sendable {
    case lastHour = "1h"
    case last6Hours = "6h"
    case last24Hours = "24h"
    case last7Days = "7d"

    var id: String { rawValue }

    var title: String { rawValue }

    var longTitle: String {
        switch self {
        case .lastHour: return "the last hour"
        case .last6Hours: return "the last 6 hours"
        case .last24Hours: return "the last 24 hours"
        case .last7Days: return "the last 7 days"
        }
    }

    func window(ending end: Date) -> TimeWindow {
        switch self {
        case .lastHour: return .lastHour(ending: end)
        case .last6Hours: return .last6Hours(ending: end)
        case .last24Hours: return .last24Hours(ending: end)
        case .last7Days: return .last7Days(ending: end)
        }
    }
}

/// Why the app is showing onboarding instead of data.
enum OnboardingReason: Sendable, Equatable {
    /// Neither the system nor the per-user database exists.
    case noDatabase
    /// The database is there but has not accumulated enough to say anything.
    case tooFewSamples(Int)
}

/// Everything one refresh produced.
struct Snapshot: Sendable {
    var report: AnalyticsReport
    /// The most recent battery reading, used for the menu bar and the header.
    /// Fresher than `report.health`, which is a median over a lookback window.
    var latest: BatterySample?
    var databasePath: String
    var generatedAt: Date
    /// Whether the database has ever recorded a single process sample, as
    /// opposed to `report.processes` simply being empty for this window.
    ///
    /// Per-process attribution needs the root sampler daemon (powermetrics
    /// needs root); a plain `batteryscoped` run only ever writes battery
    /// samples. The per-app panels use this to tell "the daemon has never
    /// run" apart from "nothing used power in this window" — the first is a
    /// setup step, the second is just a quiet window.
    var hasEverRecordedProcessSamples: Bool
    /// When per-app energy stopped being recorded, if it has. The rest of the
    /// panel keeps working through that — it falls back to CPU — so without
    /// saying so, an outage here ran for weeks unnoticed.
    var energyStoppedAt: Date? = nil
    /// The last half hour's drop and slope, for the menu bar and the trend
    /// panel. `nil` with no battery reading in the last two hours.
    var trend: DrainTrend? = nil

    /// Whether a root sampler wrote this data.
    var isSamplerPrivileged: Bool { databasePath == DBLocation.systemPath }

    /// Seconds between the newest sample and when this snapshot was taken.
    var sampleAge: TimeInterval? {
        latest.map { generatedAt.timeIntervalSince(Date(timeIntervalSince1970: Double($0.timestampMs) / 1000)) }
    }
}

/// "Your usual rate" is a week of battery rows run through the drain analyzer.
/// It moves over days, not seconds, so it is recomputed every ten minutes
/// rather than on every fifteen-second refresh.
final class UsualDrainCache: @unchecked Sendable {
    static let shared = UsualDrainCache()
    static let maxAge: TimeInterval = 600

    private let lock = NSLock()
    private var cached: (path: String, computedAt: Date, value: Double?)?

    func value(path: String, analytics: Analytics, now: Date) throws -> Double? {
        lock.lock()
        let hit = cached
        lock.unlock()
        if let hit, hit.path == path, abs(now.timeIntervalSince(hit.computedAt)) < Self.maxAge {
            return hit.value
        }

        let lookback: TimeInterval = 7 * 86_400
        let samples = try analytics.store.batterySamples(from: now.addingTimeInterval(-lookback), to: now)
        let value = DrainTrend.usualPctPerHour(samples: samples, now: now, lookback: lookback, options: analytics.options)

        lock.lock()
        cached = (path, now, value)
        lock.unlock()
        return value
    }
}

enum LoadOutcome: Sendable {
    case ready(Snapshot)
    case onboarding(OnboardingReason)
    /// The database exists but could not be read. Shown, never crashed on.
    case failure(String)
}

/// Owns the refresh loop and the one piece of state the whole interface reads.
///
/// The store is opened read-only, fresh, on every refresh: the sampler writes in
/// WAL mode so a reader can never block or corrupt it, and reopening means the
/// app recovers on its own if the daemon is installed while it is running.
@MainActor
final class AppModel: ObservableObject {

    /// With the panel closed only the thirty-minute drop comes from here, and
    /// that moves slowly. Charge and power source arrive by notification.
    static let idleInterval: TimeInterval = 60
    /// With it open, how often to ask whether the sampler has written anything.
    /// The report is rebuilt only when it has, so this is quick *and* less work
    /// than rebuilding on a timer that mostly finds nothing new.
    static let openInterval: TimeInterval = 2
    /// Rebuild anyway after this long, so a stopped sampler shows as stale.
    static let maxSnapshotAge: TimeInterval = 60

    @Published private(set) var outcome: LoadOutcome = .onboarding(.noDatabase)
    @Published private(set) var isRefreshing = false

    /// What the menu bar label needs, and nothing more.
    struct Glance: Sendable {
        var latest: BatterySample?
        var trend: DrainTrend?
    }

    /// Kept fresh on every tick whether or not the panel is open. Two hours of
    /// battery rows: milliseconds, where the full report is seconds of CPU.
    @Published private(set) var glance = Glance()

    /// macOS's own reading, updated the moment it changes.
    @Published private(set) var live: LivePower?
    private var powerMonitor: LivePowerMonitor?

    /// The menu bar's reading: the sampler's detail with the live charge.
    var menuBarSample: BatterySample? { live?.applied(to: glance.latest) ?? glance.latest }

    /// The full report is only worth building while someone is looking at it.
    /// Rebuilding it every fifteen seconds with the panel closed made this app
    /// one of the larger energy users on the machine it was measuring.
    @Published var isPanelOpen = false {
        didSet {
            guard isPanelOpen != oldValue else { return }
            if isPanelOpen { refresh() }
            if timer != nil { scheduleTimer() }
        }
    }
    private var glanceInFlight = false
    @Published var choice: WindowChoice = .last6Hours {
        didSet { if oldValue != choice { refresh() } }
    }

    /// Start of the activity slice the user has open, if any.
    @Published var selectedSlice: Date? {
        didSet { if oldValue != selectedSlice { loadBreakdown() } }
    }

    /// The open slice's detail. Loaded on demand — a breakdown is one small
    /// query per click, not something worth computing for every slice up front.
    @Published private(set) var breakdown: ActivityBreakdown?
    @Published private(set) var isLoadingBreakdown = false

    private var timer: Timer?
    private var inFlight = false
    /// Set when `choice` changes while a load is already running, so the stale
    /// in-flight result is not the last word — the completion kicks off one
    /// more refresh for whatever `choice` is by the time it lands.
    private var refreshPending = false

    init(startTimer: Bool = true) {
        guard startTimer else { return }
        live = LivePower.read()
        powerMonitor = LivePowerMonitor { [weak self] power in
            guard let self, power != self.live else { return }
            let switched = power?.externalPower != self.live?.externalPower
            self.live = power
            if switched { self.refreshGlance() }
        }
        refreshGlance()
        scheduleTimer()
    }

    private func scheduleTimer() {
        timer?.invalidate()
        let interval = isPanelOpen ? Self.openInterval : Self.idleInterval
        timer = Timer.scheduledTimer(withTimeInterval: interval, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.tick() }
        }
        // Slack lets macOS fold this into a wakeup it was making anyway.
        timer?.tolerance = interval / 4
    }

    private func tick() {
        if isPanelOpen { refreshIfNew() } else { refreshGlance() }
    }

    /// Rebuilds the report if the sampler has written since the last one.
    private func refreshIfNew() {
        guard !inFlight else { return }
        guard let snapshot, Date().timeIntervalSince(snapshot.generatedAt) < Self.maxSnapshotAge else {
            refresh()
            return
        }
        let path = snapshot.databasePath
        let seen = snapshot.latest?.timestampMs
        Task.detached(priority: .utility) {
            let now = Date()
            guard let store = try? SQLiteStore(path: path, mode: .readOnly),
                  let newest = try? store.latestBatterySample(asOf: now, lookback: 120),
                  newest.timestampMs != seen else { return }
            await MainActor.run { if self.isPanelOpen { self.refresh() } }
        }
    }

    func refreshGlance() {
        guard !glanceInFlight else { return }
        glanceInFlight = true
        let now = Date()
        Task.detached(priority: .utility) {
            let glance = AppModel.loadGlance(now: now)
            await MainActor.run {
                self.glance = glance
                self.glanceInFlight = false
            }
        }
    }

    nonisolated static func loadGlance(now: Date) -> Glance {
        guard let path = DBLocation.existingPath(),
              let analytics = try? Analytics(readOnlyPath: path)
        else { return Glance() }
        let options = DrainTrend.Options()
        let recent = (try? analytics.store.batterySamples(
            from: now.addingTimeInterval(-options.chartSeconds), to: now
        )) ?? []
        let latest = recent.last
            ?? (try? analytics.store.latestBatterySample(asOf: now, lookback: 7 * 86_400)) ?? nil
        let usual = (try? UsualDrainCache.shared.value(path: path, analytics: analytics, now: now)) ?? nil
        return Glance(
            latest: latest,
            trend: DrainTrend.make(samples: recent, now: now, usualPctPerHour: usual, options: options)
        )
    }

    deinit { timer?.invalidate() }

    /// Current snapshot, if the last refresh produced one.
    var snapshot: Snapshot? {
        if case .ready(let snapshot) = outcome { return snapshot }
        return nil
    }

    func refresh() {
        guard !inFlight else {
            // A window change (or another refresh() call) arrived mid-load.
            // The result in flight is for the choice that was current when it
            // started, which may not be current any more — queue one more
            // refresh rather than let this request vanish silently.
            refreshPending = true
            return
        }
        inFlight = true
        isRefreshing = true
        let choice = self.choice
        let now = Date()
        // Someone is looking at the panel; `.utility` would put this on the
        // efficiency cores and make them wait.
        Task.detached(priority: .userInitiated) {
            let result = AppModel.load(choice: choice, now: now)
            await MainActor.run {
                self.outcome = result
                if case .ready(let snapshot) = result {
                    self.glance = Glance(latest: snapshot.latest, trend: snapshot.trend)
                }
                self.inFlight = false
                self.isRefreshing = false
                // A window change can drop the open slice out of range; leaving
                // it selected would show detail for a bar that is not there.
                if let selected = self.selectedSlice,
                   self.snapshot?.report.activity.contains(where: { $0.start == selected }) != true {
                    self.selectedSlice = nil
                }
                if self.refreshPending {
                    self.refreshPending = false
                    self.refresh()
                }
            }
        }
    }

    /// Injects an outcome without going through the refresh loop. Used by the
    /// offscreen self-test so it can render a known state.
    func applyForTesting(_ outcome: LoadOutcome) {
        self.outcome = outcome
    }

    // MARK: - Slice detail

    /// Reads the open slice's breakdown off the main actor.
    ///
    /// Clearing the selection clears the panel immediately rather than leaving
    /// the previous slice's rows on screen while nothing is selected.
    private func loadBreakdown() {
        guard let start = selectedSlice,
              let snapshot,
              let slice = snapshot.report.activity.first(where: { $0.start == start })
        else {
            breakdown = nil
            isLoadingBreakdown = false
            return
        }

        isLoadingBreakdown = true
        let path = snapshot.databasePath
        Task.detached(priority: .userInitiated) {
            let loaded = AppModel.loadBreakdown(databasePath: path, slice: slice)
            await MainActor.run {
                // The user may have moved on while this was in flight.
                guard self.selectedSlice == start else { return }
                self.breakdown = loaded
                self.isLoadingBreakdown = false
            }
        }
    }

    nonisolated static func loadBreakdown(
        databasePath: String,
        slice: ActivitySlice
    ) -> ActivityBreakdown? {
        do {
            return try Analytics(readOnlyPath: databasePath).breakdown(for: slice)
        } catch {
            return nil
        }
    }

    // MARK: - Loading

    /// Pure, off the main actor, and total: every failure path returns a value.
    /// A missing database is the normal first-run state, not an error.
    nonisolated static func load(choice: WindowChoice, now: Date) -> LoadOutcome {
        guard let path = DBLocation.existingPath() else { return .onboarding(.noDatabase) }
        do {
            let analytics = try Analytics(readOnlyPath: path)

            // Cheap liveness check first: a fresh database with one row cannot
            // support any of the rate math, and an empty chart explains nothing.
            let count = try sampleCount(analytics: analytics, now: now)
            guard count >= 2 else { return .onboarding(.tooFewSamples(count)) }

            let report = try analytics.report(window: choice.window(ending: now), processLimit: 12)
            let latest = try analytics.store.latestBatterySample(asOf: now, lookback: 7 * 86_400)

            // The common case — the sampler is installed and this window has
            // process rows — never pays for the extra query below: it only
            // runs to disambiguate an empty `report.processes`.
            let everRecordedProcessSamples = try report.processes.isEmpty
                ? hasAnyProcessSamplesEver(analytics: analytics)
                : true

            let options = DrainTrend.Options()
            let recent = try analytics.store.batterySamples(
                from: now.addingTimeInterval(-options.chartSeconds), to: now
            )
            let trend = DrainTrend.make(
                samples: recent,
                now: now,
                usualPctPerHour: try UsualDrainCache.shared.value(path: path, analytics: analytics, now: now),
                options: options
            )

            return .ready(Snapshot(
                report: report,
                latest: latest,
                databasePath: path,
                generatedAt: now,
                hasEverRecordedProcessSamples: everRecordedProcessSamples,
                energyStoppedAt: try energyStoppedAt(store: analytics.store),
                trend: trend
            ))
        } catch {
            return .failure(summarize(error))
        }
    }

    /// Ten minutes of ticks. Fewer than this without energy is a hiccup.
    nonisolated static let energyOutageTicks = 20

    /// When per-app energy stopped, or `nil` while it is flowing, was never
    /// set up, or has had no reason to run (plugged in at a full charge).
    nonisolated static func energyStoppedAt(store: SQLiteStore) throws -> Date? {
        guard let newest = try store.newestProcessSampleDate(),
              try store.energyEligibleTicks(since: newest) >= energyOutageTicks else { return nil }
        return newest
    }

    /// SQLite errors arrive with the whole failing statement attached. The panel
    /// wants the reason, not the query.
    private nonisolated static func summarize(_ error: Error) -> String {
        let text = String(describing: error)
        let firstLine = text.split(separator: "\n", maxSplits: 1).first.map(String.init) ?? text
        return firstLine.count > 160 ? String(firstLine.prefix(160)) + "…" : firstLine
    }

    /// Counts recent samples, widening the search only when the recent past is
    /// empty, so the steady-state refresh stays a small read.
    ///
    /// Safe to materialize in full even at its widest (7-day) probe: unlike
    /// `process_samples` below, `battery_samples` has exactly one row per
    /// sample tick — no per-process fan-out — so even a week of them is at
    /// most a few tens of thousands of rows.
    private nonisolated static func sampleCount(analytics: Analytics, now: Date) throws -> Int {
        let recent = try analytics.store.batterySamples(from: now.addingTimeInterval(-3600), to: now)
        if recent.count >= 2 { return recent.count }
        return try analytics.store.batterySamples(from: now.addingTimeInterval(-7 * 86_400), to: now).count
    }

    /// Whether the database has ever recorded a process sample, independent
    /// of the currently selected window.
    ///
    /// One `SELECT 1 ... LIMIT 1` via `SQLiteStore.hasAnyProcessSamples()`.
    /// It has to be an existence query rather than a range fetch, because
    /// `process_samples` gets one row *per running task per sample tick* —
    /// at the default 30s interval, ~700 processes on an active machine, and
    /// 30 days of retention, the full table is on the order of tens of
    /// millions of rows. Earlier versions of this function fetched rows and
    /// checked `isEmpty`, which decodes every matching row into a
    /// `[ProcessSample]` first; do not go back to that.
    private nonisolated static func hasAnyProcessSamplesEver(analytics: Analytics) throws -> Bool {
        try analytics.store.hasAnyProcessSamples()
    }
}
