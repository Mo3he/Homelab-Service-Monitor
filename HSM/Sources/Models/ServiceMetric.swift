import SwiftUI

struct ServiceMetric: Identifiable {
    /// Names are unique within a service (see `uniqueNames`). A new id at every check would interrupt
    /// a drag and redraw every row.
    var id: String { label }
    var label: String
    var value: String
    var icon: String
    var color: Color = .primary
    var isAlert: Bool = false
    /// Everything the value is about, when it has room for only a few: "3: Door 12%, Lock 8% +1".
    var names: [String] = []

    var title: String { metricTitle(label) }
    /// For a page with room: "4: A, B, C, D" instead of "4: A, B +2". Longer lists are in the sheet of the value.
    var longValue: String {
        guard (3...6).contains(names.count), let more = value.range(of: ", \(names[1]) +\(names.count - 2)") else { return value }
        return value.replacingCharacters(in: more, with: names.dropFirst().map { ", " + $0 }.joined())
    }
    var isProblem: Bool { isAlert || color == .red || color == .orange }

    /// A setting of the user. Off: the row in the list has the order of the service's own page.
    static let problemsFirstKey = "hsm.problemsFirst"

    /// For the short row in the list. `problemsFirst`: then what is fine, and last what hardly ever changes.
    static func forRow(_ metrics: [ServiceMetric], problemsFirst: Bool) -> [ServiceMetric] {
        guard problemsFirst else { return metrics }
        func rank(_ metric: ServiceMetric) -> Int {
            if metric.isAlert { return 0 }
            if metric.isProblem { return 1 }
            return ["Version", "OS Version", "Location", "Response Time"].contains(metric.label) ? 3 : 2
        }
        return (0...3).flatMap { wanted in metrics.filter { rank($0) == wanted } }
    }

    /// Yellow letters are hard to read on white, so only the icon is yellow then.
    var alertTextColor: Color? { isAlert && color != .yellow ? color : nil }

    /// With the colour the user chose. Without a rule, or when it says nothing about this value, that of the app stays.
    func applying(_ rule: MetricColorRule?) -> ServiceMetric {
        guard let rule else { return self }
        var copy = self
        switch rule.result(for: value) {
        case .reached(let level): (copy.color, copy.isAlert) = (level.color, true)
        case .normal:             (copy.color, copy.isAlert) = (.green, false)
        case .off:                (copy.color, copy.isAlert) = (.secondary, false)
        case .unknown:            break
        }
        return copy
    }
}

extension MetricColorRule.Level {
    var color: Color {
        switch self {
        case .yellow: return .yellow
        case .orange: return .orange
        case .red:    return .red
        }
    }
}
