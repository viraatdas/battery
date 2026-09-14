import BatteryCore
import SwiftUI

/// What is keeping the GPU busy, in the same shape as the power list above it.
///
/// Its own list because neither of the others can show it: CPU ranking has no
/// GPU in it at all, and energy impact folds GPU in with CPU. A local model or
/// a WebGL tab can draw tens of watts while barely registering on either.
struct GPUListView: View {
    var usage: [GPUUsage]
    var onAction: () -> Void = {}

    /// Below this share, a row is the window server redrawing a cursor.
    static let minimumPercent = 1.0

    private var rows: [GPUUsage] {
        Array(usage.filter { $0.meanPercent >= Self.minimumPercent }.prefix(5))
    }

    var body: some View {
        PanelSection(
            title: "Using the GPU",
            footnote: "Share of GPU time over the last ten minutes, per app. Right-click a row, or use ⋯, to quit it."
        ) {
            VStack(spacing: 8) {
                ForEach(rows) { line($0) }
            }
        }
    }

    /// Whether there is anything worth a section.
    static func hasContent(_ usage: [GPUUsage]) -> Bool {
        usage.contains { $0.meanPercent >= minimumPercent }
    }

    private func line(_ entry: GPUUsage) -> some View {
        let target = ProcessActions.resolve(EnergyRanking.Row(
            id: entry.appName, label: entry.appName, detail: nil, kind: .application,
            category: .other, cost: entry.meanGPUMsPerS, residentBytes: nil,
            pid: entry.appPid, processName: entry.appProcess, bundlePath: entry.appPath
        ))
        return HStack(spacing: 10) {
            Image(systemName: "cpu")
                .font(.system(size: 11))
                .foregroundStyle(.purple)
                .frame(width: 16)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(entry.appName)
                        .font(.callout)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    if entry.peakGPUMsPerS >= 2 * max(entry.meanGPUMsPerS, 1) {
                        Text("peak \(Fmt.share(entry.peakGPUMsPerS / 10))")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 4)
                }
                ShareBar(fraction: entry.meanPercent / 100, color: .purple, width: 210, height: 5)
            }
            Spacer(minLength: 0)
            Text(Fmt.share(entry.meanPercent))
                .font(.callout)
                .numeric()
            ProcessActionsButton(target: target, onAction: onAction)
        }
        .processActionsContextMenu(target, onAction: onAction)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(entry.appName), \(Fmt.share(entry.meanPercent)) of the GPU")
    }
}
