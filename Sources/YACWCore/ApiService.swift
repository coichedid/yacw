import Foundation

public struct ApiServiceState: Equatable, Sendable {
    public var snapshots: [ApiSnapshot] = []
    /// Set when the latest attempt failed; the last known balance then stays (marked stale), never zeroed.
    public var failure: ProviderError?
    public var lastSuccess: Date? { snapshots.last?.ts }
    public init(snapshots: [ApiSnapshot] = [], failure: ProviderError? = nil) { self.snapshots = snapshots; self.failure = failure }
}

/// Reads the credits endpoint every `interval` (default 5 min, minimum 1 min), at least 30 s apart even when forced,
/// appends each successful reading to the JSONL history and keeps the last known balance on failure.
public actor ApiBalanceService {
    public static let defaultInterval: TimeInterval = 300
    public static let minInterval: TimeInterval = 60
    public static let minGap: TimeInterval = 30

    private let transport: @Sendable () async throws -> Data
    private let store: ApiSnapshotStore?
    private var interval: TimeInterval
    private var lastAttempt: Date?
    public private(set) var state: ApiServiceState

    /// Loads the history and applies the 90-day retention (cleanup on open).
    public init(store: ApiSnapshotStore?, interval: TimeInterval = ApiBalanceService.defaultInterval, now: Date = Date(),
                transport: @escaping @Sendable () async throws -> Data) {
        self.store = store; self.transport = transport
        self.interval = max(interval, Self.minInterval)
        store?.prune(now: now)
        state = ApiServiceState(snapshots: store?.load() ?? [])
    }

    public func setInterval(_ t: TimeInterval) { interval = max(t, Self.minInterval) }

    public func refresh(force: Bool, now: Date = Date()) async -> ApiServiceState {
        if let last = lastAttempt {
            let age = now.timeIntervalSince(last)
            if age < Self.minGap || (!force && age < interval) { return state }
        }
        lastAttempt = now
        do {
            let reading = try ApiBalanceDecoder.decode(try await transport())
            let snap = ApiSnapshot(reading, at: now)
            try? store?.append(snap)
            state.snapshots.append(snap)
            state.failure = nil
        } catch let e as ProviderError { state.failure = e }
        catch { state.failure = .offline }
        return state
    }

    /// Source switched on/off or login finished: clear the failure and let the next call go out right away.
    public func reset() { lastAttempt = nil; state.failure = nil }
}
