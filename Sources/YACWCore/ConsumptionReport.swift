import Foundation

/// Price table for the API consumption estimate. Separate from the Claude Code `pricing.json`: prices come from a secondary
/// source (`verified: false`) and some are assumed. Unknown models get no price, ever.
public struct ApiPricing: Sendable {
    public struct ModelPrice: Sendable {
        public var input, output, cacheRead, cacheWrite: Double      // USD per 1M tokens
        /// Prompt size above which the model has a pricier tier (nil = no size-based tier). Only an indication: never applied.
        public var tierPromptThreshold: Int?
        /// Prices of the long-prompt tier (above the threshold). Used only as an upper bound, never as the estimate.
        public var longPrompt: (input: Double, output: Double, cacheRead: Double, cacheWrite: Double)?
        public var assumedCacheRead = false, assumedCacheWrite = false, assumedInput = false, assumedOutput = false
        public init(input: Double, output: Double, cacheRead: Double, cacheWrite: Double) {
            self.input = input; self.output = output; self.cacheRead = cacheRead; self.cacheWrite = cacheWrite
        }
    }
    public var source: String
    public var verified: Bool
    public var limitations: String
    public var models: [String: ModelPrice]
    public init(source: String = "", verified: Bool = false, limitations: String = "", models: [String: ModelPrice] = [:]) {
        self.source = source; self.verified = verified; self.limitations = limitations; self.models = models
    }

    /// `~/Library/Application Support/YACW/pricing-api.json` wins over the bundled table.
    public static func load() throws -> ApiPricing {
        let override = AppPaths.file("pricing-api.json")
        guard let url = FileManager.default.fileExists(atPath: override.path) ? override : Resources.url("pricing-api", "json") else {
            throw ProviderError.message("pricing-api.json não encontrado no app (reinstale o YACW)")
        }
        return try decode(Data(contentsOf: url))
    }

    public static func decode(_ data: Data) throws -> ApiPricing {
        guard let o = try JSONSerialization.jsonObject(with: data) as? [String: Any], let ms = o["models"] as? [String: Any] else {
            throw ProviderError.decoding("pricing-api.json")
        }
        var p = ApiPricing(source: o["source"] as? String ?? "", verified: o["verified"] as? Bool ?? false, limitations: o["limitations"] as? String ?? "")
        for (name, v) in ms {
            guard let d = v as? [String: Any], let i = (d["input"] as? NSNumber)?.doubleValue, let out = (d["output"] as? NSNumber)?.doubleValue,
                  let cr = (d["cache_read"] as? NSNumber)?.doubleValue, let cw = (d["cache_write"] as? NSNumber)?.doubleValue else { continue }
            var m = ModelPrice(input: i, output: out, cacheRead: cr, cacheWrite: cw)
            m.tierPromptThreshold = (d["tier_prompt_threshold_tokens"] as? NSNumber)?.intValue
            if let l = d["long_prompt"] as? [String: Any], let li = (l["input"] as? NSNumber)?.doubleValue, let lo = (l["output"] as? NSNumber)?.doubleValue,
               let lr = (l["cache_read"] as? NSNumber)?.doubleValue, let lw = (l["cache_write"] as? NSNumber)?.doubleValue {
                m.longPrompt = (li, lo, lr, lw)
            }
            let a = d["assumed"] as? [String: Any] ?? [:]
            m.assumedInput = a["input"] as? Bool ?? false; m.assumedOutput = a["output"] as? Bool ?? false
            m.assumedCacheRead = a["cache_read"] as? Bool ?? false; m.assumedCacheWrite = a["cache_write"] as? Bool ?? false
            p.models[name] = m
        }
        return p
    }

    public struct Cost: Equatable, Sendable {
        public var usd: Double
        /// An assumed (not published) price was applied to a non-zero token count.
        public var assumed: Bool
        public init(usd: Double, assumed: Bool) { self.usd = usd; self.assumed = assumed }
    }

    /// Upper bound: every token at the long-prompt tier. Only when the row's average prompt is above the model's threshold
    /// (the files have no per-call data, so the true value lies between `cost` and this). nil otherwise.
    public func costUpperBound(_ r: ConsumptionRow) -> Cost? {
        guard let p = models[r.model], let l = p.longPrompt, let t = p.tierPromptThreshold, r.messages > 0,
              Double(r.input + r.cacheRead + r.cacheWrite) / Double(r.messages) > Double(t) else { return nil }
        let usd = (Double(r.input) * l.input + Double(r.output) * l.output + Double(r.cacheRead) * l.cacheRead + Double(r.cacheWrite) * l.cacheWrite) / 1e6
        return Cost(usd: usd, assumed: cost(r)?.assumed ?? false)
    }

    /// Estimated cost, or nil for a model that is not in the table (only tokens are shown then).
    public func cost(_ r: ConsumptionRow) -> Cost? {
        guard let p = models[r.model] else { return nil }
        let usd = (Double(r.input) * p.input + Double(r.output) * p.output + Double(r.cacheRead) * p.cacheRead + Double(r.cacheWrite) * p.cacheWrite) / 1e6
        let assumed = (r.input > 0 && p.assumedInput) || (r.output > 0 && p.assumedOutput)
            || (r.cacheRead > 0 && p.assumedCacheRead) || (r.cacheWrite > 0 && p.assumedCacheWrite)
        return Cost(usd: usd, assumed: assumed)
    }
}

public struct ConsumptionLine: Equatable, Sendable {
    public var agent, model: String
    public var messages, input, output, cacheRead, cacheWrite: Int
    public var cost: ApiPricing.Cost?
    /// Upper bound (long-prompt tier on every call); set only for lines with the prompt warning. `cost` is then the lower bound.
    public var costMax: ApiPricing.Cost?
    /// (input + cache read + cache write) / messages; nil when there are no messages.
    public var avgPrompt: Double?
    /// avgPrompt is above the model's tier threshold: the estimate may be too low (tier not applied).
    public var promptTierWarning = false
    /// Share of the period's priced cost (nil when this line has no price or the total is 0).
    public var share: Double?
}

public struct AgentSummary: Equatable, Sendable {
    public var agent: String
    public var tokens: Int
    public var cost: Double?
    /// cache_read / (input + cache_read + cache_write); nil when the denominator is 0.
    public var cacheHitRate: Double?
    /// False when some of the agent's models have no price: `cost` is then only the priced part (a floor).
    public var costComplete: Bool
}

public struct PeriodReport: Equatable, Sendable {
    public var dates: [String] = []
    public var lines: [ConsumptionLine] = []
    public var agents: [AgentSummary] = []
    public var totalCost: Double = 0
    /// Sum of the upper bounds (a line without a range counts its single value).
    public var totalCostMax: Double = 0
    public var hasRange: Bool { lines.contains { $0.costMax != nil } }
    public var anyAssumed = false
    /// Some line has tokens but no price (unknown model): the total cost is then a floor.
    public var hasUnpriced = false
    public var scale: Double = 1
    public var totalMessages = 0
    /// Message-weighted average prompt over all lines; nil without messages.
    public var totalAvgPrompt: Double?
    public var anyPromptTierWarning: Bool { lines.contains { $0.promptTierWarning } }
}

public struct CalibrationPoint: Equatable, Sendable {
    public var dateUTC: String
    public var spent: Double       // measured balance drop over the UTC day
    public var estimated: Double   // tokens × price for the same day (lower bound when there is a range)
    /// Upper bound of the day's estimate; equal to `estimated` when no row has a range.
    public var estimatedMax: Double
    public var hasRange: Bool { estimatedMax > estimated + 1e-12 }
    public enum Position: Equatable, Sendable { case below, within, above }
    /// Where the measured balance drop falls relative to the estimated range.
    public var position: Position { spent < estimated ? .below : (spent > estimatedMax ? .above : .within) }
    public var factor: Double      // spent / estimated
}

public enum ConsumptionReport {
    public static func cacheHitRate(input: Int, cacheRead: Int, cacheWrite: Int) -> Double? {
        let d = input + cacheRead + cacheWrite
        return d > 0 ? Double(cacheRead) / Double(d) : nil
    }

    /// (input + cache read + cache write) / messages; nil for zero messages (no division by zero).
    public static func averagePrompt(input: Int, cacheRead: Int, cacheWrite: Int, messages: Int) -> Double? {
        messages > 0 ? Double(input + cacheRead + cacheWrite) / Double(messages) : nil
    }

    /// True when the average prompt exceeds the threshold of a model that has a size-based price tier. Indication only.
    public static func promptTierWarning(avgPrompt: Double?, model: String, pricing: ApiPricing) -> Bool {
        guard let a = avgPrompt, let t = pricing.models[model]?.tierPromptThreshold else { return false }
        return a > Double(t)
    }

    /// Aggregates the given days by (agent, model). `scale` multiplies every cost (calibration against the balance; 1 = off).
    public static func period(days: [ConsumptionDay], pricing: ApiPricing, scale: Double = 1) -> PeriodReport {
        var rep = PeriodReport(); rep.dates = days.map(\.dateUTC); rep.scale = scale
        var agg: [String: ConsumptionRow] = [:]
        for d in days { for r in d.rows {
            let k = r.agent + "\u{1}" + r.model
            var a = agg[k] ?? ConsumptionRow(agent: r.agent, model: r.model)
            a.messages += r.messages; a.input += r.input; a.output += r.output; a.cacheRead += r.cacheRead; a.cacheWrite += r.cacheWrite
            agg[k] = a
        } }
        var lines = agg.values.map { r -> ConsumptionLine in
            var c = pricing.cost(r); c?.usd *= scale
            var cm = pricing.costUpperBound(r); cm?.usd *= scale
let avg = averagePrompt(input: r.input, cacheRead: r.cacheRead, cacheWrite: r.cacheWrite, messages: r.messages)
            return ConsumptionLine(agent: r.agent, model: r.model, messages: r.messages, input: r.input, output: r.output,
                                   cacheRead: r.cacheRead, cacheWrite: r.cacheWrite, cost: c, costMax: cm,
                                   avgPrompt: avg, promptTierWarning: promptTierWarning(avgPrompt: avg, model: r.model, pricing: pricing), share: nil)
        }
        rep.totalMessages = lines.reduce(0) { $0 + $1.messages }
        rep.totalAvgPrompt = averagePrompt(input: lines.reduce(0) { $0 + $1.input }, cacheRead: lines.reduce(0) { $0 + $1.cacheRead },
                                           cacheWrite: lines.reduce(0) { $0 + $1.cacheWrite }, messages: rep.totalMessages)
        rep.totalCost = lines.compactMap { $0.cost?.usd }.reduce(0, +)
        rep.totalCostMax = lines.compactMap { ($0.costMax ?? $0.cost)?.usd }.reduce(0, +)
        rep.anyAssumed = lines.contains { $0.cost?.assumed == true }
        rep.hasUnpriced = lines.contains { $0.cost == nil }
        for i in lines.indices { if let c = lines[i].cost, rep.totalCost > 0 { lines[i].share = c.usd / rep.totalCost } }
        lines.sort { ($0.cost?.usd ?? -1, $0.input + $0.output + $0.cacheRead + $0.cacheWrite, $0.agent, $0.model)
                   > ($1.cost?.usd ?? -1, $1.input + $1.output + $1.cacheRead + $1.cacheWrite, $1.agent, $1.model) }
        rep.lines = lines
        var perAgent: [String: (ConsumptionRow, Double?, Bool)] = [:]
        for l in lines {
            var (row, cost, complete) = perAgent[l.agent] ?? (ConsumptionRow(agent: l.agent, model: ""), nil, true)
            row.input += l.input; row.output += l.output; row.cacheRead += l.cacheRead; row.cacheWrite += l.cacheWrite
            if let c = l.cost { cost = (cost ?? 0) + c.usd } else { complete = false }
            perAgent[l.agent] = (row, cost, complete)
        }
        rep.agents = perAgent.map { k, v in
            AgentSummary(agent: k, tokens: v.0.tokenTotal, cost: v.1,
                         cacheHitRate: cacheHitRate(input: v.0.input, cacheRead: v.0.cacheRead, cacheWrite: v.0.cacheWrite), costComplete: v.2)
        }.sorted { ($0.cost ?? -1, $0.tokens, $1.agent) > ($1.cost ?? -1, $1.tokens, $0.agent) }
        return rep
    }

    /// Informative calibration: for closed UTC days whose file is not partial, whose models are all priced and whose balance
    /// snapshots span the whole day (within `tolerance`) without a recharge, factor = measured balance drop / estimated cost.
    /// Newest day first. Never applied unless the user turns "calibrar pelo saldo" on.
    public static func calibration(days: [ConsumptionDay], pricing: ApiPricing, snapshots: [ApiSnapshot], now: Date,
                                   tolerance: TimeInterval = 1800) -> [CalibrationPoint] {
        var out: [CalibrationPoint] = []
        for d in days.sorted(by: { $0.dateUTC > $1.dateUTC }) {
            guard !d.isPartial, let start = d.dayStart else { continue }
            let end = start.addingTimeInterval(86400)
            guard end <= now else { continue }
            let costs = d.rows.map { pricing.cost($0) }
            guard !costs.isEmpty, !costs.contains(where: { $0 == nil }) else { continue }
            let est = costs.compactMap { $0?.usd }.reduce(0, +)
            let estMax = d.rows.compactMap { (pricing.costUpperBound($0) ?? pricing.cost($0))?.usd }.reduce(0, +)
            let snaps = snapshots.filter { $0.ts >= start && $0.ts <= end }.sorted { $0.ts < $1.ts }
            guard let first = snaps.first, let last = snaps.last, snaps.count >= 2,
                  first.ts <= start.addingTimeInterval(tolerance), last.ts >= end.addingTimeInterval(-tolerance),
                  ApiAnalysis.segments(snaps).segments.count == 1 else { continue }
            let spent = first.value - last.value
            guard spent > 0, est >= 0.01 else { continue }
            out.append(CalibrationPoint(dateUTC: d.dateUTC, spent: spent, estimated: est, estimatedMax: estMax, factor: spent / est))
        }
        return out
    }
}
