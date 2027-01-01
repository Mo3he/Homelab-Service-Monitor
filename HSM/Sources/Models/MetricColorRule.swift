import Foundation

/// The number that a value shows, in a unit that can be compared: "900 MB" is less than "4.8 GB".
struct MetricReading: Equatable {
    enum Family: Equatable { case count, bytes, bytesPerSecond, time, percent, degrees }

    let number: Double
    /// As shown, such as "GB". Empty when it says nothing about the size, as in "3 films".
    let unit: String
    let family: Family
    private let factor: Double

    /// In the smallest unit of its family.
    var size: Double { number * factor }

    /// The first number of the text. "10.4 GB / 15.1 GB" becomes a percentage. nil without a number.
    init?(_ text: String) {
        let found = Self.readings(in: text, limit: 2)
        guard let first = found.first else { return nil }
        if found.count == 2, first.family == .bytes, found[1].family == .bytes, found[1].size > 0, text.contains(" / ") {
            self.init(number: first.size / found[1].size * 100, unit: "%")
        } else {
            self = first
        }
    }

    init(number: Double, unit: String) {
        let known = Self.known(unit)
        self.number = number
        self.unit = known == nil ? "" : unit
        family = known?.family ?? .count
        factor = known?.factor ?? 1
    }

    private static func readings(in text: String, limit: Int) -> [MetricReading] {
        let pattern = #"(-?\d{1,3}(?:,\d{3})+(?:\.\d+)?|-?\d+(?:\.\d+)?)\s?([A-Za-z%°]+(?:/s)?)?"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return [] }
        return regex.matches(in: text, range: NSRange(text.startIndex..., in: text)).prefix(limit).compactMap { match in
            guard let range = Range(match.range(at: 1), in: text),
                  let number = Double(text[range].replacingOccurrences(of: ",", with: "")) else { return nil }
            return MetricReading(number: number, unit: Range(match.range(at: 2), in: text).map { String(text[$0]) } ?? "")
        }
    }

    private static func known(_ unit: String) -> (family: Family, factor: Double)? {
        switch unit {
        case "%":              return (.percent, 1)
        case "°C", "°F", "°":  return (.degrees, 1)
        case "K", "k":         return (.count, 1e3)
        case "M":              return (.count, 1e6)
        case "ms":             return (.time, 0.001)
        case "s", "sec":       return (.time, 1)
        case "m", "min":       return (.time, 60)
        case "h":              return (.time, 3600)
        case "d", "day", "days": return (.time, 86400)
        default:
            let isRate = unit.hasSuffix("/s")
            let name = isRate ? String(unit.dropLast(2)) : unit
            guard let power = ["B", "KB", "MB", "GB", "TB", "PB"].firstIndex(of: name) else { return nil }
            return (isRate ? .bytesPerSecond : .bytes, pow(1024, Double(power)))
        }
    }
}

/// From where on the user wants a value of one service in yellow, orange or red, or that it has no colour at all.
/// Without a rule the app decides.
struct MetricColorRule: Codable, Equatable {
    enum Level: String, CaseIterable { case yellow, orange, red }

    /// false for values such as free space, where less is worse.
    var higherIsWorse = true
    var yellow: Double?
    var orange: Double?
    var red: Double?
    /// The unit of the numbers, as the value showed it when the user typed them.
    var unit = ""
    /// true: no colour, and never a problem. Optional, because build 11 saved rules without it.
    var isOff: Bool?

    static let off = MetricColorRule(isOff: true)

    var isEmpty: Bool { isOff != true && yellow == nil && orange == nil && red == nil }

    subscript(level: Level) -> Double? {
        switch level {
        case .yellow: return yellow
        case .orange: return orange
        case .red:    return red
        }
    }

    enum Result: Equatable {
        case reached(Level)
        case normal
        /// The user wants no colour.
        case off
        /// No number, or one that cannot be compared with the limits.
        case unknown
    }

    /// The worst level that is reached, from its limit on.
    func result(for text: String) -> Result {
        if isOff == true { return .off }
        guard let reading = MetricReading(text) else { return .unknown }
        for level in Level.allCases.reversed() {
            guard let number = self[level] else { continue }
            let limit = MetricReading(number: number, unit: unit)
            // 0 is the same in every unit.
            guard limit.family == reading.family || reading.number == 0 || number == 0 else { return .unknown }
            if higherIsWorse ? reading.size >= limit.size : reading.size <= limit.size { return .reached(level) }
        }
        return .normal
    }
}

/// The colour rules of the user: service, then label. `CloudSettingsSync` takes the key to the other devices.
enum MetricColorRules {
    static let key = "hsm.metricColors"

    static func load(_ defaults: UserDefaults = .standard) -> [String: [String: MetricColorRule]] {
        defaults.data(forKey: key).flatMap { try? JSONDecoder().decode([String: [String: MetricColorRule]].self, from: $0) } ?? [:]
    }

    static func rule(_ id: UUID, _ label: String, _ defaults: UserDefaults = .standard) -> MetricColorRule? {
        load(defaults)[id.uuidString]?[label]
    }

    /// nil or an empty rule goes back to the colours of the app.
    static func set(_ rule: MetricColorRule?, _ id: UUID, _ label: String, _ defaults: UserDefaults = .standard) {
        var all = load(defaults)
        var own = all[id.uuidString] ?? [:]
        own[label] = rule.flatMap { $0.isEmpty ? nil : $0 }
        all[id.uuidString] = own.isEmpty ? nil : own
        save(all, defaults)
    }

    static func removeAll(for id: UUID, _ defaults: UserDefaults = .standard) {
        var all = load(defaults)
        guard all.removeValue(forKey: id.uuidString) != nil else { return }
        save(all, defaults)
    }

    private static func save(_ all: [String: [String: MetricColorRule]], _ defaults: UserDefaults) {
        if let data = try? JSONEncoder().encode(all) { defaults.set(data, forKey: key) }
    }
}
