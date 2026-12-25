#if canImport(SwiftUI)
import SwiftUI
#endif

enum ServiceStatus: String, Codable {
    case online, degraded, offline, checking, unknown
    /// Not checked, because it cannot be reached from the current network. Only for display.
    case paused

    /// Versions up to 1.1.2 do not know "paused", and one unknown value makes their whole list
    /// unreadable. So it is never written.
    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(self == .paused ? ServiceStatus.unknown.rawValue : rawValue)
    }

    /// The result of a check, and not a state in between.
    var isMeasured: Bool { self == .online || self == .degraded || self == .offline }

    var icon: String {
        switch self {
        case .online:    return "checkmark.circle.fill"
        case .degraded:  return "exclamationmark.circle.fill"
        case .offline:   return "xmark.circle.fill"
        case .checking:  return "arrow.clockwise.circle.fill"
        case .unknown:   return "questionmark.circle.fill"
        case .paused:    return "pause.circle.fill"
        }
    }

    var label: String {
        switch self {
        case .online:    return "Online"
        case .degraded:  return "Degraded"
        case .offline:   return "Offline"
        case .checking:  return "Refreshing"
        case .unknown:   return "Unknown"
        case .paused:    return "Paused"
        }
    }
}

#if canImport(SwiftUI)
extension ServiceStatus {
    var color: Color {
        switch self {
        case .online:    return .green
        case .degraded:  return .orange
        case .offline:   return .red
        case .checking:  return .yellow
        case .unknown, .paused: return .gray
        }
    }
}
#endif
