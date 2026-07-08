import Foundation

/// Coalesces a burst of write requests into a single write after a short delay, so a caller
/// that records N updates within one refresh cycle (e.g. one per service) doesn't force N
/// synchronous disk writes. Used by every store that persists on every `record()`/`save()`
/// call: `LiveDataStore`, `UptimeStore`, `StatusHistoryStore`, `MetricHistoryStore`.
@MainActor
final class DebouncedSaver {
    private let delay: Duration
    private let write: () -> Void
    private var task: Task<Void, Never>?

    init(delay: Duration = .seconds(2), write: @escaping () -> Void) {
        self.delay = delay
        self.write = write
    }

    /// Schedules a write `delay` from now, replacing any pending one.
    func schedule() {
        task?.cancel()
        task = Task { [delay, write] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled else { return }
            write()
        }
    }

    /// Writes immediately if a write is pending (app backgrounding / BG task about to end).
    func flush() {
        guard task != nil else { return }
        task?.cancel()
        task = nil
        write()
    }
}
