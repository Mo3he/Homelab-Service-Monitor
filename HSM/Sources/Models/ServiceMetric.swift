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

    var title: String { metricTitle(label) }
    var isProblem: Bool { isAlert || color == .red || color == .orange }

    /// For the short row in the list: problems first, and last what hardly ever changes. Otherwise the order stays.
    static func forRow(_ metrics: [ServiceMetric]) -> [ServiceMetric] {
        func rank(_ metric: ServiceMetric) -> Int {
            if metric.isAlert { return 0 }
            if metric.isProblem { return 1 }
            return ["Version", "OS Version", "Location", "Response Time"].contains(metric.label) ? 3 : 2
        }
        return (0...3).flatMap { wanted in metrics.filter { rank($0) == wanted } }
    }
}
