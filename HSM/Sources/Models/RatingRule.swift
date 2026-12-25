import Foundation

/// When the app may ask for a rating: after a week of use, at a moment when all is well, and once
/// per version. Apple decides if the question is really shown, at most three times a year.
struct RatingRule: Codable, Equatable {
    private(set) var daysUsed = 0
    private var lastDay: Date?
    private var askedIn: String?

    mutating func appOpened(on date: Date, calendar: Calendar = .current) {
        let day = calendar.startOfDay(for: date)
        guard day != lastDay else { return }
        lastDay = day
        daysUsed += 1
    }

    mutating func mayAsk(version: String, services: Int, allFine: Bool) -> Bool {
        guard daysUsed >= 7, services > 0, allFine, askedIn != version else { return false }
        askedIn = version
        return true
    }
}
