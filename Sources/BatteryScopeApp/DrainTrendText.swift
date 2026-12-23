import BatteryCore
import Foundation

/// Every string the drain trend shows, in one testable place.
enum TrendText {

    /// `30m` for a whole window, the actual span when unplugged partway in.
    static func span(_ drop: DrainTrend.Drop, window: TimeInterval) -> String {
        Fmt.hoursMinutes((drop.coversWholeWindow ? window : drop.seconds) / 3600)
    }

    /// `↓2.4%` over the usual half hour, `↓1.1%/8m` when unplugged for less.
    /// Beside the charge, on a notched screen, every point is a neighbour's.
    static func menuBar(_ drop: DrainTrend.Drop, window: TimeInterval) -> String {
        let amount = "↓" + Fmt.drop(drop.percent).replacingOccurrences(of: "−", with: "")
        return drop.coversWholeWindow ? amount : "\(amount)/\(span(drop, window: window))"
    }

    /// `in the last 30m`, or `in the 8m since unplugged`.
    static func caption(_ drop: DrainTrend.Drop, window: TimeInterval) -> String {
        drop.coversWholeWindow
            ? "in the last \(span(drop, window: window))"
            : "in the \(span(drop, window: window)) since unplugged"
    }

    static func title(_ pace: DrainTrend.Pace) -> String {
        switch pace {
        case .light: return "Light"
        case .moderate: return "Moderate"
        case .heavy: return "Heavy"
        case .extreme: return "Very heavy"
        }
    }

    /// One sentence answering "is that a lot?".
    static func verdict(_ trend: DrainTrend) -> String {
        guard let pace = trend.pace else {
            return "Not enough time on battery yet to fit a slope — give it a few minutes."
        }

        var sentence = "\(title(pace)) drain"
        if let times = trend.timesUsual, let usual = trend.usualPctPerHour {
            let usualText = Fmt.rate(usual)
            if times >= 1.3 {
                sentence += ", \(String(format: "%.1f", times))× your usual \(usualText)"
            } else if times <= 0.77 {
                sentence += ", below your usual \(usualText)"
            } else {
                sentence += ", about your usual \(usualText)"
            }
        }

        switch trend.direction {
        case .speedingUp?: sentence += ", and climbing over the last 10 minutes."
        case .easingOff?: sentence += ", but easing off over the last 10 minutes."
        case .steady?: sentence += ", holding steady."
        case nil: sentence += "."
        }
        return sentence
    }
}
