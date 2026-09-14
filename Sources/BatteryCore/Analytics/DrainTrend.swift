import Foundation

/// How fast the battery is falling right now, and whether that is a lot.
///
/// `DrainSeries` answers "where did the battery go over six hours". This
/// answers the question a glance at the menu bar actually carries: how much did
/// I just lose, what is the slope, and is that slope unusual for this Mac. Pure
/// and clock-free like the rest of the analytics layer.
///
/// The level shown is the OS percentage, but every difference and slope is
/// taken on the raw mAh counter when the Mac reports one. macOS's integer
/// percent both quantizes and wanders — 86 → 88 → 86 inside three minutes on
/// battery was measured on real hardware — which makes a thirty-minute
/// difference of it, let alone a slope, mostly noise.
public struct DrainTrend: Sendable, Equatable {

    /// How hard the battery is being drawn on, from the fitted slope alone.
    public enum Pace: Int, Sendable, Comparable, CaseIterable {
        case light
        case moderate
        case heavy
        case extreme

        /// Cutoffs in percentage points per hour. Around 5%/hr is a MacBook
        /// doing light work with the screen on; 20%/hr empties a full battery
        /// in five hours, which is compiling, rendering, or a runaway process.
        public init(pctPerHour: Double) {
            switch pctPerHour {
            case ..<6: self = .light
            case ..<12: self = .moderate
            case ..<20: self = .heavy
            default: self = .extreme
            }
        }

        public static func < (lhs: Pace, rhs: Pace) -> Bool { lhs.rawValue < rhs.rawValue }
    }

    /// The last few minutes against the whole recent window.
    public enum Direction: Sendable, Equatable {
        case speedingUp
        case steady
        case easingOff
    }

    /// Charge lost in the current stretch on battery, clipped to the recent window.
    public struct Drop: Sendable, Equatable {
        /// Percentage points, never negative.
        public var percent: Double
        /// Seconds between the first and newest reading the drop spans.
        public var seconds: TimeInterval
        /// On battery for the whole window, rather than unplugged partway into it.
        public var coversWholeWindow: Bool
    }

    /// A least-squares line through charge over time.
    public struct Fit: Sendable, Equatable {
        public var start: Date
        public var end: Date
        /// The line's value at `start` and `end` — not the readings there.
        public var startCharge: Double
        public var endCharge: Double
        /// Positive while draining.
        public var pctPerHour: Double
    }

    public struct ChargePoint: Sendable, Equatable, Identifiable {
        public var date: Date
        public var charge: Double
        public var onBattery: Bool
        /// Increments at each sleep gap, so a chart breaks the line there
        /// instead of drawing a straight edge across hours it has no data for.
        public var segment: Int
        public var id: Date { date }
    }

    /// The derivative: a short rolling fit, one per reading.
    public struct RatePoint: Sendable, Equatable, Identifiable {
        public var date: Date
        /// Positive while draining; clamped at zero, since a gauge ticking up
        /// by a few mAh on battery is noise rather than the pack recharging.
        public var pctPerHour: Double
        /// One per awake stretch on battery.
        public var segment: Int
        public var id: Date { date }
    }

    public struct Options: Sendable, Equatable {
        /// The window the headline drop and slope are measured over.
        public var recentSeconds: TimeInterval = 30 * 60
        /// The tail compared against the whole window to decide `direction`.
        public var shortSeconds: TimeInterval = 10 * 60
        /// How much history the charts get.
        public var chartSeconds: TimeInterval = 2 * 3600
        /// Width of each rolling fit behind `rate`.
        public var rateWindowSeconds: TimeInterval = 5 * 60
        /// Below this much on-battery time a drop is not worth a label.
        public var minimumDropSeconds: TimeInterval = 60
        /// Below this span a slope is dominated by the gauge's step size.
        public var minimumFitSeconds: TimeInterval = 4 * 60

        public init() {}
    }

    public var generatedAt: Date
    public var recentSeconds: TimeInterval
    public var isOnBattery: Bool
    /// The OS percentage of the newest reading.
    public var currentCharge: Double
    public var drop: Drop?
    /// Slope over the recent window's newest awake stretch on battery.
    public var fit: Fit?
    /// Same, over only the last `shortSeconds`.
    public var shortFit: Fit?
    /// This Mac's typical on-battery rate, when there is history to say.
    public var usualPctPerHour: Double?
    public var charge: [ChargePoint]
    public var rate: [RatePoint]

    public var pace: Pace? { fit.map { Pace(pctPerHour: max(0, $0.pctPerHour)) } }

    public var direction: Direction? {
        // The short fit is part of the long one, so it only says anything when
        // the long fit carries a meaningful stretch of earlier history too.
        guard let fit, let shortFit, shortFit.start.timeIntervalSince(fit.start) >= 120 else { return nil }
        let difference = shortFit.pctPerHour - fit.pctPerHour
        let margin = max(3, 0.3 * abs(fit.pctPerHour))
        if difference > margin { return .speedingUp }
        if difference < -margin { return .easingOff }
        return .steady
    }

    /// The fitted slope as a multiple of the usual rate.
    public var timesUsual: Double? {
        guard let fit, let usualPctPerHour, usualPctPerHour >= 1 else { return nil }
        return max(0, fit.pctPerHour) / usualPctPerHour
    }

    // MARK: - Building

    public static func make(
        samples: [BatterySample],
        now: Date,
        usualPctPerHour: Double? = nil,
        options: Options = Options()
    ) -> DrainTrend? {
        let readings = samples
            .map(Reading.init)
            .filter { $0.date <= now && $0.date >= now.addingTimeInterval(-options.chartSeconds) }
            .sorted { $0.date < $1.date }
        guard let latest = readings.last else { return nil }
        let last = readings.count - 1

        let charges = chargeScale(readings)
        let sleepThreshold = sleepThreshold(readings)

        // Three groupings over the same readings: chart segments break only at
        // sleep; battery runs break when plugged in (a sleep on battery still
        // lost charge, and still counts toward "dropped in the last 30 min");
        // awake runs break at both, because a slope across a sleep gap is not
        // a rate anything was drawn at.
        var chargePoints: [ChargePoint] = []
        var batteryRunOf = [Int?](repeating: nil, count: readings.count)
        var awakeRunOf = [Int?](repeating: nil, count: readings.count)
        var segment = 0
        var batteryRun = -1
        var awakeRun = -1
        for index in readings.indices {
            let reading = readings[index]
            let gap = index > 0 && reading.date.timeIntervalSince(readings[index - 1].date) > sleepThreshold
            if gap { segment += 1 }
            if !reading.onPower {
                let continues = index > 0 && !readings[index - 1].onPower
                // Plugged in and unplugged again during a sleep reads as a
                // battery run with a rise in the middle; split it there.
                let roseAcrossGap = gap && charges[index] > charges[index - 1] + 0.5
                if !continues || roseAcrossGap {
                    batteryRun += 1
                    awakeRun += 1
                } else if gap {
                    awakeRun += 1
                }
                batteryRunOf[index] = batteryRun
                awakeRunOf[index] = awakeRun
            }
            chargePoints.append(ChargePoint(
                date: reading.date,
                charge: charges[index],
                onBattery: !reading.onPower,
                segment: segment
            ))
        }

        let windowStart = now.addingTimeInterval(-options.recentSeconds)

        var drop: Drop?
        if let run = batteryRunOf[last] {
            let members = readings.indices.filter { batteryRunOf[$0] == run }
            if let firstInRun = members.first,
               let firstInWindow = members.first(where: { readings[$0].date >= windowStart }) {
                let seconds = latest.date.timeIntervalSince(readings[firstInWindow].date)
                if seconds >= options.minimumDropSeconds {
                    drop = Drop(
                        percent: max(0, charges[firstInWindow] - charges[last]),
                        seconds: seconds,
                        coversWholeWindow: readings[firstInRun].date < windowStart
                    )
                }
            }
        }

        func fit(since start: Date) -> Fit? {
            guard let run = awakeRunOf[last] else { return nil }
            let members = readings.indices.filter { awakeRunOf[$0] == run && readings[$0].date >= start }
            guard members.count >= 3, let first = members.first,
                  latest.date.timeIntervalSince(readings[first].date) >= options.minimumFitSeconds,
                  let line = leastSquares(members.map {
                      (readings[$0].date.timeIntervalSince(latest.date), charges[$0])
                  })
            else { return nil }
            let startOffset = readings[first].date.timeIntervalSince(latest.date)
            return Fit(
                start: readings[first].date,
                end: latest.date,
                startCharge: line.intercept + line.slope * startOffset,
                endCharge: line.intercept,
                pctPerHour: -line.slope * 3600
            )
        }

        var rate: [RatePoint] = []
        for index in readings.indices {
            guard let run = awakeRunOf[index] else { continue }
            var first = index
            while first > 0, awakeRunOf[first - 1] == run,
                  readings[index].date.timeIntervalSince(readings[first - 1].date) <= options.rateWindowSeconds {
                first -= 1
            }
            let span = readings[index].date.timeIntervalSince(readings[first].date)
            guard index - first >= 2, span >= options.rateWindowSeconds * 0.6,
                  let line = leastSquares((first...index).map {
                      (readings[$0].date.timeIntervalSince(readings[index].date), charges[$0])
                  })
            else { continue }
            rate.append(RatePoint(date: readings[index].date, pctPerHour: max(0, -line.slope * 3600), segment: run))
        }

        return DrainTrend(
            generatedAt: now,
            recentSeconds: options.recentSeconds,
            isOnBattery: !latest.onPower,
            currentCharge: latest.percent,
            drop: drop,
            fit: fit(since: windowStart),
            shortFit: fit(since: now.addingTimeInterval(-options.shortSeconds)),
            usualPctPerHour: usualPctPerHour,
            charge: chargePoints,
            rate: rate
        )
    }

    /// This Mac's typical rate on battery: the median half-hour rate over the
    /// lookback, or `nil` with under an hour of discharge to take it from.
    public static func usualPctPerHour(
        samples: [BatterySample],
        now: Date,
        lookback: TimeInterval = 7 * 86_400,
        options: AnalyticsOptions = AnalyticsOptions()
    ) -> Double? {
        let window = TimeWindow(start: now.addingTimeInterval(-lookback), end: now)
        let series = DrainAnalyzer.analyze(samples: samples, window: window, bucket: .halfHour, options: options)
        guard series.dischargingSeconds >= 3600, let median = series.medianPctPerHour, median > 0 else { return nil }
        return median
    }

    // MARK: - Math

    struct Reading {
        var date: Date
        var percent: Double
        var rawCurrentMah: Double?
        var rawMaxMah: Double?
        var onPower: Bool

        init(_ sample: BatterySample) {
            date = Date(timeIntervalSince1970: Double(sample.timestampMs) / 1000)
            percent = sample.percent
            rawCurrentMah = sample.rawCurrentMah
            rawMaxMah = sample.rawMaxMah
            onPower = sample.isCharging || sample.externalPower
        }
    }

    /// Charge per reading, anchored to the newest OS percentage.
    ///
    /// With raw mAh on every reading, each value is the newest percentage plus
    /// its mAh difference from the newest reading, over a single capacity — so
    /// the curve's shape comes from the fine-grained counter and its level
    /// still agrees with the number in the header. Without, it is the integer
    /// percentage, which fits worse but is all there is.
    static func chargeScale(_ readings: [Reading]) -> [Double] {
        guard let latest = readings.last,
              let latestRaw = latest.rawCurrentMah,
              let capacity = latest.rawMaxMah, capacity > 0,
              readings.allSatisfy({ $0.rawCurrentMah?.isFinite == true })
        else { return readings.map(\.percent) }
        return readings.map { latest.percent + ($0.rawCurrentMah! - latestRaw) / capacity * 100 }
    }

    /// The same rule `DrainAnalyzer` uses: three nominal intervals, floored.
    static func sleepThreshold(_ readings: [Reading]) -> TimeInterval {
        var deltas: [Double] = []
        for index in readings.indices.dropFirst() {
            let delta = readings[index].date.timeIntervalSince(readings[index - 1].date)
            if delta > 0 { deltas.append(delta) }
        }
        let interval = DrainAnalyzer.median(deltas) ?? AnalyticsOptions().assumedSampleIntervalSeconds
        return max(interval * 3, AnalyticsOptions().minimumSleepGapSeconds)
    }

    /// Ordinary least squares, `y = intercept + slope * x`.
    static func leastSquares(_ points: [(x: Double, y: Double)]) -> (slope: Double, intercept: Double)? {
        guard points.count >= 2 else { return nil }
        let count = Double(points.count)
        let meanX = points.reduce(0) { $0 + $1.x } / count
        let meanY = points.reduce(0) { $0 + $1.y } / count
        var covariance = 0.0
        var variance = 0.0
        for point in points {
            covariance += (point.x - meanX) * (point.y - meanY)
            variance += (point.x - meanX) * (point.x - meanX)
        }
        guard variance > 0 else { return nil }
        let slope = covariance / variance
        guard slope.isFinite else { return nil }
        return (slope, meanY - slope * meanX)
    }
}
