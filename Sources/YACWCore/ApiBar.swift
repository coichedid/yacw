import Foundation

public enum BarPin: String, CaseIterable, Sendable { case auto, claude, api }
public enum BarView: Equatable, Sendable { case claude, api }

/// Menu bar alternation between the Claude limits view and the API balance view, and the alert that pins the API view.
public enum ApiBar {
    /// Alert: forecast below `days` days, or balance below `balance`. A threshold of 0 (or less) disables that rule.
    public static func alert(_ r: ApiReport, days: Double, balance: Double) -> Bool {
        if days > 0, let d = r.daysLeft, d < days { return true }
        if balance > 0, let b = r.balance, b < balance { return true }
        return false
    }

    /// Pure rotation: wall-clock slots of `interval` seconds alternate Claude / API. With no API data the bar is the Claude view.
    /// An active alert pins the API view in auto mode; an explicit pin by the user always wins.
    public static func view(now: Date, interval: Double, pin: BarPin, apiAvailable: Bool, alertActive: Bool) -> BarView {
        guard apiAvailable else { return .claude }
        switch pin {
        case .claude: return .claude
        case .api: return .api
        case .auto:
            if alertActive { return .api }
            let slot = Int((now.timeIntervalSince1970 / max(interval, 1)).rounded(.down))
            return slot % 2 == 0 ? .claude : .api
        }
    }

    /// "US$ 13,37 · ~8d"; "· —" with no consumption; no suffix without a forecast; " ⚠" when the balance is stale.
    public static func text(_ r: ApiReport, stale: Bool) -> String {
        guard let b = r.balance, let c = r.currency else { return "API —" }
        var s = ApiFormat.money(b, code: c)
        if let d = r.daysLeft { s += " · ~" + (d >= 1 ? "\(Int(d.rounded()))d" : "\(max(1, Int(d * 24)))h") }
        else if r.condition == .noConsumption { s += " · —" }
        if stale { s += " ⚠" }
        return s
    }
}

public enum ApiFormat {
    /// pt_BR locale with the account's currency code ("US$ 13,37").
    public static func money(_ v: Double, code: String) -> String {
        let f = NumberFormatter(); f.locale = Locale(identifier: "pt_BR"); f.numberStyle = .currency; f.currencyCode = code
        return f.string(from: v as NSNumber) ?? "—"
    }
}
