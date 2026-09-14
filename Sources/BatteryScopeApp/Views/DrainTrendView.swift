import BatteryCore
import Charts
import SwiftUI

/// What the menu bar number means: how much was lost, the slope, and whether
/// that slope is a lot.
///
/// Two small charts, one question each. The first is charge with the fitted
/// line laid over the stretch it was fitted to, so the slope is something you
/// can see rather than take on trust. The second is the derivative — a rolling
/// five-minute slope — so a spike in drain reads as a spike.
struct DrainTrendView: View {
    var trend: DrainTrend

    var body: some View {
        PanelSection(title: "Drain trend", footnote: footnote) {
            VStack(alignment: .leading, spacing: 10) {
                headline
                Text(TrendText.verdict(trend))
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                if trend.charge.count >= 2 { chargeChart }
                if trend.rate.count >= 2 { rateChart }
            }
        } accessory: {
            if let pace = trend.pace {
                Text(TrendText.title(pace))
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(pace.color)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2)
                    .background(pace.color.opacity(0.15), in: Capsule(style: .continuous))
            }
        }
    }

    private var footnote: String {
        var text = "Slope is a straight-line fit to the last 30 minutes on battery; sleep and charging are left out."
        if trend.usualPctPerHour != nil { text += " Usual is your median rate over the past week." }
        return text
    }

    private var accent: Color { trend.pace?.color ?? .secondary }

    private var headline: some View {
        HStack(alignment: .firstTextBaseline, spacing: 18) {
            if let drop = trend.drop {
                figure(Fmt.drop(drop.percent), caption: TrendText.caption(drop, window: trend.recentSeconds))
            }
            if let fit = trend.fit {
                figure(Fmt.rate(max(0, fit.pctPerHour)), caption: "fitted slope")
            }
            if let short = trend.shortFit, trend.direction != nil {
                figure(Fmt.rate(max(0, short.pctPerHour)), caption: "last 10 minutes")
            }
            Spacer(minLength: 0)
        }
    }

    private func figure(_ value: String, caption: String) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(value)
                .font(.title3.weight(.medium))
                .numeric()
            Text(caption)
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
    }

    private var domain: ClosedRange<Date> {
        let start = trend.charge.first?.date ?? trend.generatedAt.addingTimeInterval(-3600)
        return start...max(trend.generatedAt, start.addingTimeInterval(60))
    }

    private var chargeChart: some View {
        Chart {
            if let fit = trend.fit {
                RectangleMark(xStart: .value("From", fit.start), xEnd: .value("To", fit.end))
                    .foregroundStyle(accent.opacity(0.08))
            }
            ForEach(trend.charge) { point in
                LineMark(
                    x: .value("Time", point.date),
                    y: .value("Charge", point.charge),
                    series: .value("Segment", "charge-\(point.segment)")
                )
                .foregroundStyle(point.onBattery ? Color.secondary : Color.green)
                .lineStyle(StrokeStyle(lineWidth: 1.5))
            }
            if let fit = trend.fit {
                LineMark(x: .value("Time", fit.start), y: .value("Charge", fit.startCharge), series: .value("Segment", "fit"))
                    .foregroundStyle(accent)
                    .lineStyle(StrokeStyle(lineWidth: 2.5, lineCap: .round, dash: [5, 3]))
                LineMark(x: .value("Time", fit.end), y: .value("Charge", fit.endCharge), series: .value("Segment", "fit"))
                    .foregroundStyle(accent)
                    .lineStyle(StrokeStyle(lineWidth: 2.5, lineCap: .round, dash: [5, 3]))
            }
        }
        .chartXScale(domain: domain)
        .chartYScale(domain: .automatic(includesZero: false))
        .chartYAxisLabel("%", position: .leading)
        .chartXAxis {
            AxisMarks(values: .automatic(desiredCount: 4)) { _ in
                AxisGridLine()
                AxisValueLabel(format: .dateTime.hour().minute())
            }
        }
        .frame(height: 96)
        .accessibilityLabel("Battery charge over the last two hours, with the fitted slope")
    }

    private var rateChart: some View {
        Chart {
            ForEach(trend.rate) { point in
                LineMark(
                    x: .value("Time", point.date),
                    y: .value("Rate", point.pctPerHour),
                    series: .value("Segment", "rate-\(point.segment)")
                )
                .foregroundStyle(accent)
                .interpolationMethod(.monotone)
            }
            if let usual = trend.usualPctPerHour {
                RuleMark(y: .value("Usual", usual))
                    .foregroundStyle(.secondary.opacity(0.7))
                    .lineStyle(StrokeStyle(lineWidth: 1, dash: [3, 3]))
                    .annotation(position: .top, alignment: .leading, spacing: 1) {
                        Text("usual")
                            .font(.caption2)
                            .foregroundStyle(.tertiary)
                    }
            }
        }
        .chartXScale(domain: domain)
        .chartYAxisLabel("%/hr", position: .leading)
        .chartYAxis { AxisMarks(values: .automatic(desiredCount: 3)) }
        .chartXAxis {
            AxisMarks(values: .automatic(desiredCount: 4)) { _ in
                AxisGridLine()
                AxisValueLabel(format: .dateTime.hour().minute())
            }
        }
        .frame(height: 76)
        .accessibilityLabel("Drain rate over the last two hours, five-minute rolling slope")
    }
}

extension DrainTrend.Pace {
    var color: Color {
        switch self {
        case .light: return .green
        case .moderate: return .blue
        case .heavy: return .orange
        case .extreme: return .red
        }
    }
}
