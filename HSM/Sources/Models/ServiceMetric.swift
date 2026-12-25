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
}
