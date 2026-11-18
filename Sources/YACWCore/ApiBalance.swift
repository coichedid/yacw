import Foundation

/// Endpoint of the "API Anthropic" source (undocumented, can change without notice):
/// `GET https://platform.claude.com/api/organizations/<org-id>/prepaid/credits`, run inside the app's WebView.
/// The organization id is typed in Settings; it never appears in logs, fixtures or commits.
public enum ApiEndpoint {
    public static let host = "platform.claude.com"
    public static let pathPrefix = "/api/organizations/"

    /// Only a conservative id alphabet is accepted, so the typed text can never alter the path or the host.
    public static func isValidOrgId(_ text: String) -> Bool {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (1...64).contains(t.count) else { return false }
        return t.unicodeScalars.allSatisfy { ($0.value < 128) && (CharacterSet.alphanumerics.contains($0) || $0 == "-" || $0 == "_") }
    }

    public static func creditsURL(orgId: String) -> URL? {
        let t = orgId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard isValidOrgId(t) else { return nil }
        return URL(string: "https://\(host)\(pathPrefix)\(t)/prepaid/credits")
    }

    /// https, host exactly `platform.claude.com`, path under `/api/organizations/`.
    public static func validate(_ url: URL) -> Bool {
        url.scheme == "https" && url.host == host && url.user == nil && url.port == nil
            && url.path.hasPrefix(pathPrefix) && url.path.count > pathPrefix.count
    }
}

/// One reading of the prepaid credit balance (see docs/samples/anthropic-prepaid-credits.sanitized.json).
public struct ApiBalanceReading: Equatable, Sendable {
    public var amountMinor: Int
    public var exponent: Int
    public var currency: String
    /// One signature per tranche: `granted_at|granted_amount_minor_units` (no tranche id is kept).
    public var tranches: [String]
    public var nextExpiresAt: Date?
    public init(amountMinor: Int, exponent: Int, currency: String, tranches: [String] = [], nextExpiresAt: Date? = nil) {
        self.amountMinor = amountMinor; self.exponent = exponent; self.currency = currency
        self.tranches = tranches; self.nextExpiresAt = nextExpiresAt
    }
    public var value: Double { Double(amountMinor) / pow(10, Double(exponent)) }
}

public enum ApiBalanceDecoder {
    /// Official app balance: `balance.credits.amount_minor / 10^exponent`; when that is absent or malformed, the top-level
    /// `amount` with exponent 2. Everything else (nulls, missing tranches, unknown keys) is tolerated. A response that gives
    /// neither a balance nor a currency is `endpointChanged`, never a guessed number.
    public static func decode(_ data: Data) throws -> ApiBalanceReading {
        guard let o = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            throw ProviderError.endpointChanged("resposta não é um objeto JSON")
        }
        var minor: Int?, exponent = 2
        if let c = (o["balance"] as? [String: Any])?["credits"] as? [String: Any],
           let m = integer(c["amount_minor"]), m >= 0, let e = integer(c["exponent"]), (0...4).contains(e) {
            minor = m; exponent = e
        } else if let a = integer(o["amount"]), a >= 0 {
            minor = a
        }
        guard let amount = minor else { throw ProviderError.endpointChanged("saldo ausente (balance.credits e amount)") }
        guard let cur = o["currency"] as? String, cur.count == 3 else { throw ProviderError.endpointChanged("currency ausente ou inválido") }

        var sigs: [String] = []
        for t in (o["tranches"] as? [Any]) ?? [] {
            guard let d = t as? [String: Any], let at = d["granted_at"] as? String, let g = integer(d["granted_amount_minor_units"]) else { continue }
            sigs.append("\(at)|\(g)")
        }
        return ApiBalanceReading(amountMinor: amount, exponent: exponent, currency: cur.uppercased(), tranches: sigs,
                                 nextExpiresAt: (o["next_expires_at"] as? String).flatMap(ApiDates.parse))
    }

    /// Whole JSON numbers only (a fractional "minor" amount would be a different unit than the sample's).
    private static func integer(_ v: Any?) -> Int? {
        guard let n = v as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID() else { return nil }
        let d = n.doubleValue
        guard d.isFinite, d == d.rounded(), abs(d) < 1e15 else { return nil }
        return Int(d)
    }
}

public enum ApiDates {
    public static func parse(_ s: String) -> Date? {
        let a = ISO8601DateFormatter()
        if let d = a.date(from: s) { return d }
        let b = ISO8601DateFormatter(); b.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return b.date(from: s)
    }
    public static func format(_ d: Date) -> String { ISO8601DateFormatter().string(from: d) }
}
