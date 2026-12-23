import BatteryCore
import SwiftUI

/// The whole panel. Its only job is ordering and spacing — every number it shows
/// was computed before it was handed the snapshot.
struct PopoverView: View {
    @ObservedObject var model: AppModel

    var body: some View {
        Group {
            switch model.outcome {
            case .onboarding(let reason):
                OnboardingView(reason: reason)
            case .failure(let message):
                FailureView(message: message) { model.refresh() }
            case .ready(let snapshot):
                ready(snapshot)
            }
        }
        .frame(width: Metrics.popoverWidth)
        .onAppear { model.isPanelOpen = true }
        .onDisappear { model.isPanelOpen = false }
    }

    private func ready(_ snapshot: Snapshot) -> some View {
        VStack(spacing: 0) {
            ScrollView(.vertical) {
                PopoverContent(
                    snapshot: snapshot,
                    live: model.live,
                    choice: $model.choice,
                    selectedSlice: $model.selectedSlice,
                    breakdown: model.breakdown,
                    isLoadingBreakdown: model.isLoadingBreakdown,
                    onAction: { model.refresh() }
                )
            }
            .frame(maxHeight: Metrics.popoverMaxHeight)

            Divider()
            toolbar(snapshot)
        }
    }

    private func toolbar(_ snapshot: Snapshot) -> some View {
        HStack(spacing: 8) {
            Button {
                model.refresh()
            } label: {
                Label("Refresh", systemImage: "arrow.clockwise")
                    .labelStyle(.iconOnly)
            }
            .buttonStyle(.borderless)
            .disabled(model.isRefreshing)
            .help("Re-read the sample database now")

            // A `TimelineView` rather than reading `Date()` in `body`: this
            // label needs to keep ticking ("just now" → "20s ago" → …) between
            // refreshes, and a plain `Date()` here only re-evaluates when
            // something else happens to redraw the toolbar.
            TimelineView(.periodic(from: snapshot.generatedAt, by: 1)) { context in
                Text("Updated \(Fmt.age(context.date.timeIntervalSince(snapshot.generatedAt)))")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
                    .numeric()
            }

            Spacer(minLength: 0)

            MoreMenuView(databasePath: snapshot.databasePath)

            Button("Quit") { NSApplication.shared.terminate(nil) }
                .buttonStyle(.borderless)
                .font(.caption)
                .foregroundStyle(.secondary)
                .keyboardShortcut("q")
        }
        .padding(.horizontal, Metrics.inset)
        .padding(.vertical, 8)
    }
}

/// The scrolling body: every section, in reading order. Split out from
/// `PopoverView` so the whole stack can be rendered and inspected without a
/// scroll view around it.
struct PopoverContent: View {
    var snapshot: Snapshot
    var live: LivePower? = nil
    @Binding var choice: WindowChoice
    var selectedSlice: Binding<Date?> = .constant(nil)
    var breakdown: ActivityBreakdown?
    var isLoadingBreakdown = false
    /// After quitting something from the list, re-read so it drops off.
    var onAction: () -> Void = {}

    var body: some View {
        VStack(alignment: .leading, spacing: Metrics.sectionSpacing) {
            StatusHeaderView(status: StatusSummary(snapshot: snapshot, live: live))

            if let stoppedAt = snapshot.energyStoppedAt {
                EnergyOutageView(stoppedAt: stoppedAt, now: snapshot.generatedAt)
            }

            // What the menu bar number means, and whether it is a lot. Only on
            // battery: plugged in, there is no drain to have a trend.
            if let trend = snapshot.trend, trend.isOnBattery {
                SectionDivider()
                DrainTrendView(trend: trend)
            }

            SectionDivider()

            // The headline, and for most people the only thing they read: what
            // is using power, named by terminal tab rather than by terminal.
            EnergyListView(
                ranking: snapshot.report.energyRanking,
                cpuCount: snapshot.report.machine?.cpuCount,
                onAction: onAction
            )

            // Only when something is actually keeping the GPU busy.
            if GPUListView.hasContent(snapshot.report.gpu) {
                SectionDivider()
                GPUListView(usage: snapshot.report.gpu, onAction: onAction)
            }

            SectionDivider()

            // The day at a glance, with a click-through for any five minutes.
            ActivityChartView(
                slices: snapshot.report.activity,
                machine: snapshot.report.machine,
                selection: selectedSlice,
                choice: $choice,
                window: snapshot.report.window,
                windowTitle: choice.longTitle
            )

            if breakdown != nil || isLoadingBreakdown {
                SectionDivider()
                SliceBreakdownView(
                    breakdown: breakdown,
                    isLoading: isLoadingBreakdown,
                    isSamplerPrivileged: snapshot.isSamplerPrivileged,
                    onDismiss: { selectedSlice.wrappedValue = nil }
                )
            }

            // Everything below is diagnosis rather than the daily question, so
            // it only appears when there is something wrong to report. A panel
            // that is always on screen saying "nothing is wrong" is clutter.
            if !snapshot.report.stalls.isEmpty {
                SectionDivider()
                SystemPressureView(
                    pressure: snapshot.report.pressure,
                    stalls: snapshot.report.stalls,
                    windowTitle: choice.longTitle,
                    diskBytesPerSecond: snapshot.report.diskBytesPerSecond
                )
            }

            if !snapshot.report.insights.isEmpty {
                SectionDivider()
                InsightsView(
                    insights: snapshot.report.insights,
                    windowTitle: choice.longTitle
                )
            }

            SectionDivider()

            BatteryHealthView(health: snapshot.report.health)
        }
        .padding(.bottom, Metrics.sectionSpacing)
    }
}

/// Per-app energy used to be recorded and no longer is.
struct EnergyOutageView: View {
    var stoppedAt: Date
    var now: Date

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Label(
                "Per-app energy stopped \(Fmt.age(now.timeIntervalSince(stoppedAt)))",
                systemImage: "exclamationmark.triangle.fill"
            )
            .font(.callout.weight(.medium))
            .foregroundStyle(.orange)
            Text("Apps are ranked by CPU until it is back. Restarting the sampler usually fixes it:")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            CommandBox(command: SamplerInstall.restartCommand)
        }
        .padding(.horizontal, Metrics.inset)
    }
}

/// The database exists but would not open or read. Never fatal: the sampler may
/// simply be mid-write, and the next refresh usually clears it.
struct FailureView: View {
    var message: String
    var retry: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("Couldn't read the sample database", systemImage: "exclamationmark.triangle.fill")
                .font(.headline)
                .foregroundStyle(.orange)
            Text("This is usually temporary — the sampler writes in WAL mode and the next refresh normally succeeds.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Text(message)
                .font(.system(.caption, design: .monospaced))
                .foregroundStyle(.tertiary)
                .textSelection(.enabled)
                .lineLimit(4)
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                Button("Try again", action: retry)
                Spacer()
                Button("Quit") { NSApplication.shared.terminate(nil) }
                    .buttonStyle(.borderless)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(Metrics.inset)
        .frame(width: Metrics.popoverWidth, alignment: .leading)
    }
}
