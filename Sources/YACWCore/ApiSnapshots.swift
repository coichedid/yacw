import Foundation

/// A stored reading: one line of `~/Library/Application Support/YACW/api/balance.jsonl`.
/// Holds no token, cookie, organization id or tranche id.
public struct ApiSnapshot: Equatable, Sendable {
    public var ts: Date
    public var amountMinor: Int
    public var exponent: Int
    public var currency: String
    public var tranches: [String]
    public var nextExpiresAt: Date?
    public init(ts: Date, amountMinor: Int, exponent: Int, currency: String, tranches: [String] = [], nextExpiresAt: Date? = nil) {
        self.ts = ts; self.amountMinor = amountMinor; self.exponent = exponent; self.currency = currency
        self.tranches = tranches; self.nextExpiresAt = nextExpiresAt
    }
    public init(_ r: ApiBalanceReading, at: Date) {
        self.init(ts: at, amountMinor: r.amountMinor, exponent: r.exponent, currency: r.currency, tranches: r.tranches, nextExpiresAt: r.nextExpiresAt)
    }
    public var value: Double { Double(amountMinor) / pow(10, Double(exponent)) }
}

/// Append-only JSONL history of balance readings, 90 days of retention (cleaned when the app opens).
public struct ApiSnapshotStore: Sendable {
    public static let retentionDays = 90
    public var url: URL
    public init(url: URL = AppPaths.supportDirectory().appendingPathComponent("api/balance.jsonl")) { self.url = url }

    public static func encode(_ s: ApiSnapshot) -> String {
        var o: [String: Any] = ["ts": ApiDates.format(s.ts), "amount_minor": s.amountMinor, "exponent": s.exponent,
                                "currency": s.currency, "tranches": s.tranches]
        if let e = s.nextExpiresAt { o["next_expires_at"] = ApiDates.format(e) }
        let d = (try? JSONSerialization.data(withJSONObject: o, options: [.sortedKeys])) ?? Data()
        return String(decoding: d, as: UTF8.self)
    }

    /// Malformed lines are skipped, never fatal.
    public static func decode(line: String) -> ApiSnapshot? {
        guard let o = (try? JSONSerialization.jsonObject(with: Data(line.utf8))) as? [String: Any],
              let ts = (o["ts"] as? String).flatMap(ApiDates.parse),
              let m = (o["amount_minor"] as? NSNumber)?.intValue, let e = (o["exponent"] as? NSNumber)?.intValue,
              (0...4).contains(e), let c = o["currency"] as? String else { return nil }
        return ApiSnapshot(ts: ts, amountMinor: m, exponent: e, currency: c, tranches: (o["tranches"] as? [String]) ?? [],
                           nextExpiresAt: (o["next_expires_at"] as? String).flatMap(ApiDates.parse))
    }

    public func load() -> [ApiSnapshot] {
        guard let text = try? String(contentsOf: url, encoding: .utf8) else { return [] }
        return text.split(separator: "\n").compactMap { Self.decode(line: String($0)) }.sorted { $0.ts < $1.ts }
    }

    public func append(_ s: ApiSnapshot) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let line = Data((Self.encode(s) + "\n").utf8)
        if let h = try? FileHandle(forWritingTo: url) { defer { try? h.close() }; h.seekToEndOfFile(); h.write(line) }
        else { try line.write(to: url) }
    }

    /// Drops lines older than the retention window (and unparseable ones); rewrites the file only if something went.
    @discardableResult
    public func prune(now: Date = Date()) -> Int {
        guard let text = try? String(contentsOf: url, encoding: .utf8) else { return 0 }
        let cutoff = now.addingTimeInterval(-Double(Self.retentionDays) * 86400)
        let lines = text.split(separator: "\n").map(String.init)
        let kept = lines.filter { Self.decode(line: $0).map { $0.ts >= cutoff } ?? false }
        guard kept.count != lines.count else { return 0 }
        try? (kept.map { $0 + "\n" }.joined()).write(to: url, atomically: true, encoding: .utf8)
        return lines.count - kept.count
    }
}
