import Foundation

public enum ApiPace: Equatable, Sendable {
    /// Fewer than 2 snapshots in the window, or less than 1 h between the first and the last.
    case insufficient
    /// No drop in the window (the balance never rises inside a segment).
    case noConsumption
    case rate(perDay: Double, spent: Double, over: TimeInterval)
}

public struct ApiRecharge: Equatable, Sendable {
    public enum Reason: Equatable, Sendable { case balanceRose, newTranche }
    public var at: Date
    public var reason: Reason
    public init(at: Date, reason: Reason) { self.at = at; self.reason = reason }
}

public enum ApiForecastWindow: Equatable, Sendable { case hours24, days7 }

public struct ApiReport: Equatable, Sendable {
    public var latest: ApiSnapshot?
    public var balance: Double? { latest?.value }
    public var currency: String? { latest?.currency }
    public var pace24: ApiPace = .insufficient
    public var pace7: ApiPace = .insufficient
    /// The pace the forecast is based on (nil = none usable).
    public var basis: ApiForecastWindow?
    public var ratePerDay: Double?
    public var daysLeft: Double?
    public var depletionDate: Date?
    public var nextExpiresAt: Date?
    /// `next_expires_at` falls before the estimated depletion date.
    public var expiresBeforeDepletion = false
    public var recharges: [ApiRecharge] = []
    public init(latest: ApiSnapshot? = nil) { self.latest = latest }

    /// Spent in the window inside the current segment (nil when not computable, 0 when no consumption).
    public func spent(_ w: ApiForecastWindow) -> Double? {
        switch w == .hours24 ? pace24 : pace7 {
        case .rate(_, let s, _): return s
        case .noConsumption: return 0
        case .insufficient: return nil
        }
    }

    public enum Condition: Equatable, Sendable { case noData, insufficient, noConsumption, ok }
    public var condition: Condition {
        if latest == nil { return .noData }
        if ratePerDay != nil { return .ok }
        if pace24 == .noConsumption || pace7 == .noConsumption { return .noConsumption }
        return .insufficient
    }
}

/// Pure functions over the snapshot history.
public enum ApiAnalysis {
    /// Below this drop (in currency units) the 24 h pace is considered too small and the 7-day window is preferred.
    public static let minDropFor24h = 0.03
    public static let minSpan: TimeInterval = 3600

    /// A new segment starts when the balance rises between two snapshots or a tranche signature appears that the
    /// previous snapshot did not have (or the currency changes). The pace never crosses a segment boundary.
    public static func segments(_ snaps: [ApiSnapshot]) -> (segments: [[ApiSnapshot]], recharges: [ApiRecharge]) {
        let s = snaps.sorted { $0.ts < $1.ts }
        var segs: [[ApiSnapshot]] = [], recharges: [ApiRecharge] = []
        for cur in s {
            guard let prev = segs.last?.last else { segs.append([cur]); continue }
            if cur.currency != prev.currency { segs.append([cur]); continue }
            let rose = cur.value > prev.value + 1e-9
            let newTranche = !Set(cur.tranches).isSubset(of: Set(prev.tranches))
            if rose || newTranche {
                recharges.append(ApiRecharge(at: cur.ts, reason: rose ? .balanceRose : .newTranche))
                segs.append([cur])
            } else { segs[segs.count - 1].append(cur) }
        }
        return (segs, recharges)
    }

    public static func pace(segment: [ApiSnapshot], window: TimeInterval, now: Date) -> ApiPace {
        let inWindow = segment.filter { $0.ts >= now.addingTimeInterval(-window) && $0.ts <= now }
        guard inWindow.count >= 2, let first = inWindow.first, let last = inWindow.last else { return .insufficient }
        let dt = last.ts.timeIntervalSince(first.ts)
        guard dt >= minSpan else { return .insufficient }
        let spent = first.value - last.value
        guard spent > 1e-9 else { return .noConsumption }
        return .rate(perDay: spent / dt * 86400, spent: spent, over: dt)
    }

    public static func report(_ snaps: [ApiSnapshot], now: Date) -> ApiReport {
        let (segs, recharges) = segments(snaps)
        var r = ApiReport(latest: segs.last?.last)
        r.recharges = recharges
        guard let seg = segs.last, let latest = seg.last else { return r }
        r.nextExpiresAt = latest.nextExpiresAt
        r.pace24 = pace(segment: seg, window: 86400, now: now)
        r.pace7 = pace(segment: seg, window: 7 * 86400, now: now)

        // Forecast basis: the 24 h pace, unless its drop is under 3 cents and the 7-day window has a rate.
        if case .rate(let p, let spent, _) = r.pace24, spent >= minDropFor24h { r.ratePerDay = p; r.basis = .hours24 }
        else if case .rate(let p, _, _) = r.pace7 { r.ratePerDay = p; r.basis = .days7 }
        else if case .rate(let p, _, _) = r.pace24 { r.ratePerDay = p; r.basis = .hours24 }

        if let rate = r.ratePerDay, rate > 0 {
            let days = latest.value / rate
            r.daysLeft = days
            let end = now.addingTimeInterval(days * 86400)
            r.depletionDate = end
            if let exp = latest.nextExpiresAt, exp < end { r.expiresBeforeDepletion = true }
        }
        return r
    }
}
