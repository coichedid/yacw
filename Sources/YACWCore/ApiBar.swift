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

/// Tone of the API figures in the menu bar, popover and panel (the app maps it to the same colors the Claude view uses).
public enum ApiTone: Equatable, Sendable { case ok, attention, critical, neutral }

public struct ApiToneLimits: Equatable, Sendable {
    public var criticalDays: Double, criticalBalance: Double, attentionDays: Double, attentionBalance: Double
    public init(criticalDays: Double = 3, criticalBalance: Double = 5, attentionDays: Double = 7, attentionBalance: Double = 10) {
        self.criticalDays = criticalDays; self.criticalBalance = criticalBalance
        self.attentionDays = attentionDays; self.attentionBalance = attentionBalance
    }
}

public struct BarPart: Equatable, Sendable {
    public var text: String
    /// nil = the muted prefix color.
    public var tone: ApiTone?
    public init(_ text: String, _ tone: ApiTone?) { self.text = text; self.tone = tone }
}

extension ApiBar {
    /// critical: forecast < critical days OR balance < critical balance (a limit of 0 disables that rule).
    /// attention: forecast < attention days OR balance < attention balance (0 disables).
    /// ok: a valid forecast above both limits. neutral (never green): stale balance or failed read (session expired,
    /// endpoint changed, offline), no balance, insufficient data, no consumption.
    public static func tone(_ r: ApiReport, stale: Bool, limits: ApiToneLimits) -> ApiTone {
        guard let bal = r.balance, !stale else { return .neutral }
        let days = r.daysLeft
        func below(_ d: Double?, _ limit: Double) -> Bool { limit > 0 && d.map { $0 < limit } == true }
        if below(days, limits.criticalDays) || (limits.criticalBalance > 0 && bal < limits.criticalBalance) { return .critical }
        if below(days, limits.attentionDays) || (limits.attentionBalance > 0 && bal < limits.attentionBalance) { return .attention }
        return days != nil ? .ok : .neutral
    }

    /// Menu bar prefix: the API view always says "API"; the Claude view uses the chosen name ("Claude" / "YACW").
    /// Empty when the "show prefix" preference is off.
    public static func prefix(view: BarView, showPrefix: Bool, claudeName: String) -> String {
        guard showPrefix else { return "" }
        return (view == .api ? "API" : claudeName) + " "
    }

    /// Text of the API view in the menu bar, as colored parts.
    public static func apiParts(_ r: ApiReport, stale: Bool, tone: ApiTone, showPrefix: Bool) -> [BarPart] {
        var out: [BarPart] = []
        let p = prefix(view: .api, showPrefix: showPrefix, claudeName: "")
        if !p.isEmpty { out.append(BarPart(p, nil)) }
        out.append(BarPart(text(r, stale: stale), tone))
        return out
    }
}

public enum ApiFormat {
    /// pt_BR locale with the account's currency code ("US$ 13,37").
    public static func money(_ v: Double, code: String) -> String {
        let f = NumberFormatter(); f.locale = Locale(identifier: "pt_BR"); f.numberStyle = .currency; f.currencyCode = code
        return f.string(from: v as NSNumber) ?? "—"
    }
}
