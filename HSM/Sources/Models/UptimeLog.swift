import Foundation

/// The checks of one service, counted per hour. A month is about 740 numbers, no matter how often
/// the service is checked. Until 1.1.2 every check was kept and the oldest were dropped after 8640,
/// which is 3 days at one check per 30 seconds.
struct UptimeLog: Codable, Equatable {
    /// Hours since 1970: how many checks, and how many of them found the service online.
    private var hours: [Int: [Int]] = [:]
    private var started: Date?

    static let days = 31

    private static func hour(_ date: Date) -> Int { Int((date.timeIntervalSince1970 / 3600).rounded(.down)) }

    mutating func add(online: Bool, at date: Date) {
        let hour = Self.hour(date)
        let count = hours[hour] ?? [0, 0]
        if hours[hour] == nil { hours = hours.filter { $0.key > hour - Self.days * 24 } }
        hours[hour] = [count[0] + 1, count[1] + (online ? 1 : 0)]
        started = min(started ?? date, date)
    }

    /// When the first check was, as far as the counts go back.
    var first: Date? {
        guard let oldest = hours.keys.min() else { return nil }
        return max(started ?? .distantPast, Date(timeIntervalSince1970: Double(oldest) * 3600))
    }

    /// Share of checks that found it online. nil with fewer than 2 checks in the period.
    func percent(days: Int, now: Date = Date()) -> Double? {
        let from = Self.hour(now) - days * 24
        var all = 0, online = 0
        for (hour, count) in hours where hour > from && count.count == 2 {
            all += count[0]
            online += count[1]
        }
        return all >= 2 ? Double(online) / Double(all) * 100 : nil
    }
}
