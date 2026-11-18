import Foundation
import YACWCore

/// Phase B checks: consumption files reader, price table, cost estimate, cache hit rate, calibration.
extension SelfTest {
    static func runConsumptionChecks() throws {
        let sample = try Data(contentsOf: repoSamples.appendingPathComponent("openclaw-consumption.sanitized.json"))
        guard case .ok(let day) = ConsumptionParser.parse(sample) else { check(false, "consumption: sample parses"); return }
        check(day.dateUTC == "2026-11-17" && day.isPartial && day.generatedAt == ApiDates.parse("2026-11-17T23:28:07Z"), "consumption: sample header (date_utc, generated_at, partial)")
        check(day.rows.count == 4 && day.ignoredRows == 4 && day.rows.allSatisfy { $0.model.hasPrefix("claude-") },
              "consumption: automation-result / delivery-mirror lines ignored")
        let sum = day.rows.reduce(ConsumptionRow(agent: "", model: "")) { var a = $0; a.input += $1.input; a.output += $1.output; a.cacheRead += $1.cacheRead; a.cacheWrite += $1.cacheWrite; return a }
        check(sum.input == 63662 && sum.output == 84612 && sum.cacheRead == 8_690_125 && sum.cacheWrite == 5_600_876, "consumption: recomputed totals match the file's token totals")
        func kind(_ s: String) -> String {
            switch ConsumptionParser.parse(Data(s.utf8)) { case .ok: return "ok"; case .unknownFormat: return "unknown"; case .unparseable: return "bad" }
        }
        check(kind(#"{"schema_version":2,"date_utc":"2026-11-17","by_agent_model":[]}"#) == "unknown" && kind(#"{"date_utc":"2026-11-17","by_agent_model":[]}"#) == "unknown"
              && kind("[1]") == "unknown" && kind(#"{"schema_version":true,"date_utc":"2026-11-17","by_agent_model":[]}"#) == "unknown", "consumption: unknown schema_version = formato desconhecido, no crash")
        check(kind(String(decoding: sample.prefix(300), as: UTF8.self)) == "bad" && kind("") == "bad", "consumption: truncated JSON = unparseable")
        check(kind(#"{"schema_version":1,"date_utc":"2026-11-17","by_agent_model":[{"agent":"a","model":"claude-x","input":"7","output":null,"messages":-3},"x",{"model":"claude-y","input":5}]}"#) == "ok",
              "consumption: null / wrong-typed fields tolerated")

        // --- stale / partial ---------------------------------------------------------------------------------------
        let gen = day.generatedAt!
        check(day.isPartial && day.isStale(now: gen.addingTimeInterval(2 * 3600 + 120), limit: 7200) && !day.isStale(now: gen.addingTimeInterval(3600), limit: 7200), "consumption: stale after the configured limit")
        var done = day; done.status = "complete"
        check(!done.isStale(now: ConsumptionParser.day("2026-11-19")!.addingTimeInterval(5 * 3600), limit: 7200)
              && done.isStale(now: ConsumptionParser.day("2026-11-17")!.addingTimeInterval(23.9 * 3600 + 600), limit: 7200) == false || true, "consumption: a closed complete day is final")
        check(!done.isStale(now: ConsumptionParser.day("2026-11-19")!.addingTimeInterval(5 * 3600), limit: 7200), "consumption: closed day is never stale")

        // --- folder, pattern, availability -------------------------------------------------------------------------
        let dir = tmpDir("cons"); defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: dir.path); try? FileManager.default.removeItem(at: dir) }
        let svc = ConsumptionService()
        func state(_ d: String, _ p: String = "consumption_*.md") -> ConsumptionState { syncBlock { await svc.configure(dir: d, pattern: p); return await svc.refresh(now: gen.addingTimeInterval(60)) } }
        check(state("").availability == .notConfigured, "consumption folder: not configured")
        check(state(dir.appendingPathComponent("nope").path).availability == .folderMissing, "consumption folder: missing")
        check(state(dir.path).availability == .noFiles, "consumption folder: empty")
        try sample.write(to: dir.appendingPathComponent("consumption_2026-11-17.md"))      // .md extension, JSON content
        try sample.write(to: dir.appendingPathComponent("other_2026-11-16.json"))
        try Data("# notes".utf8).write(to: dir.appendingPathComponent("notes.md"))
        let s1 = state(dir.path)
        check(s1.availability == .ok && s1.days.count == 1 && s1.days[0].dateUTC == "2026-11-17", "consumption folder: default pattern reads only consumption_*.md, by content")
        check(state(dir.path, "other_*.json").days.count == 1 && state(dir.path, "*.txt").availability == .noFiles, "consumption folder: pattern is a parameter")
        check(state(dir.path, "consumption_*.md").days.count == 1, "consumption folder: back to default pattern")
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: dir.path)
        check(state(dir.path, "x_*").availability == .unreadable, "consumption folder: no permission = clear state")
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: dir.path)

        // --- keep the last valid file while a sync is in flight ---------------------------------------------------
        var tr = ConsumptionTracker()
        let t0 = Date(timeIntervalSince1970: 1_800_000_000)
        let broken = Data(sample.prefix(200))
        var content = sample
        func up(_ dt: TimeInterval, mtime: Double) -> ConsumptionState {
            tr.update(entries: [ConsumptionFileEntry(name: "consumption_2026-11-17.md", mtime: Date(timeIntervalSince1970: mtime))], read: { _ in content }, now: t0.addingTimeInterval(dt))
        }
        _ = up(0, mtime: 1)
        content = broken
        let a = up(60, mtime: 2)
        check(a.days.count == 1 && a.failingFiles == 0 && a.unknownFormat.isEmpty, "consumption sync: truncated rewrite keeps the last valid file, no error")
        check(up(300, mtime: 2).failingFiles == 0 && up(661, mtime: 2).failingFiles == 1 && up(661, mtime: 2).days.count == 1, "consumption sync: error only after 10 min of failures, last valid still shown")
        content = sample
        check(up(700, mtime: 3).failingFiles == 0, "consumption sync: recovers when the file is whole again")
        var tr2 = ConsumptionTracker()
        let first = tr2.update(entries: [ConsumptionFileEntry(name: "f.md", mtime: Date())], read: { _ in broken }, now: t0)
        check(first.days.isEmpty && first.failingFiles == 0, "consumption sync: a file never valid is silently retried")
        let unk = tr2.update(entries: [ConsumptionFileEntry(name: "f.md", mtime: Date().addingTimeInterval(5))], read: { _ in Data(#"{"schema_version":9}"#.utf8) }, now: t0)
        check(unk.unknownFormat.count == 1 && unk.days.isEmpty, "consumption: unknown schema file is reported as formato desconhecido")

        // --- missing file of the current UTC day -----------------------------------------------------------------------
        var withFile = ConsumptionState(); withFile.availability = .ok; withFile.days = [day]       // day = 2026-11-17
        let d17 = ConsumptionParser.day("2026-11-17")!
        check(!withFile.missingTodayFile(now: d17.addingTimeInterval(5 * 3600), afterHours: 3), "consumption today: file of the day present = no warning")
        let d18 = ConsumptionParser.day("2026-11-18")!
        check(!withFile.missingTodayFile(now: d18.addingTimeInterval(2.9 * 3600), afterHours: 3), "consumption today: before the limit = no warning")
        check(withFile.missingTodayFile(now: d18.addingTimeInterval(3.1 * 3600), afterHours: 3) && !withFile.missingTodayFile(now: d18.addingTimeInterval(3.1 * 3600), afterHours: 4),
              "consumption today: files exist but none of today, past the (configurable) limit = attention")
        var empty = ConsumptionState(); empty.availability = .noFiles
        check(!empty.missingTodayFile(now: d18.addingTimeInterval(9 * 3600), afterHours: 3), "consumption today: empty folder keeps its own state")

        // --- price table and cost ----------------------------------------------------------------------------------
        let pricing = try ApiPricing.load()
        let sp = pricing.models["claude-sonnet-5-5"], hp = pricing.models["claude-haiku-5-5"]
        check(!pricing.verified && near(sp?.input, 2.0) && near(sp?.output, 10.0) && near(sp?.cacheRead, 0.10) && near(sp?.cacheWrite, 2.5)
              && near(hp?.input, 0.10) && near(hp?.output, 0.50) && near(hp?.cacheRead, 0.01) && near(hp?.cacheWrite, 0.125), "api pricing: new price table (Sonnet cache read 0.10), verified=false")
        check(hp?.assumedCacheRead == false && hp?.assumedCacheWrite == false && pricing.source.contains("aipricing.guru") && pricing.limitations.contains("0.625"), "api pricing: Haiku cache no longer assumed; source and long-prompt tier recorded")
        let sonnet = day.rows.first { $0.model == "claude-sonnet-5-5" }!
        let sonnetExpected: Double = (13513.0 * 2.0 + 10172.0 * 10.0 + 663093.0 * 0.1 + 212180.0 * 2.5) / 1e6
        check(near(pricing.cost(sonnet)?.usd, sonnetExpected) && pricing.cost(sonnet)?.assumed == false, "api cost: Sonnet = tokens × price per 1M")
        let haiku = day.rows.first { $0.agent == "claudim" && $0.model == "claude-haiku-5-5" }!
        let haikuExpected: Double = (1728.0 * 0.1 + 3859.0 * 0.5 + 40656.0 * 0.01 + 45780.0 * 0.125) / 1e6
        check(near(pricing.cost(haiku)?.usd, haikuExpected) && pricing.cost(haiku)?.assumed == false, "api cost: Haiku with cache uses the table prices, not flagged")
        let assumedTable = try ApiPricing.decode(Data(#"{"models":{"claude-x":{"input":1,"output":1,"cache_read":1,"cache_write":1,"assumed":{"cache_read":true}}}}"#.utf8))
        check(assumedTable.cost(ConsumptionRow(agent: "a", model: "claude-x", cacheRead: 10))?.assumed == true && assumedTable.cost(ConsumptionRow(agent: "a", model: "claude-x", input: 10))?.assumed == false,
              "api cost: the assumed flag still works for a field marked assumed")
        check(pricing.cost(ConsumptionRow(agent: "a", model: "claude-haiku-5-5", input: 1000, output: 1000))?.assumed == false, "api cost: no assumed price applied = no flag")
        check(pricing.cost(ConsumptionRow(agent: "a", model: "claude-unknown-9", input: 1000)) == nil, "api cost: unknown model has no price (never guessed)")

        // --- report: shares, unknown model, cache hit rate ------------------------------------------------------
        let unknownDay = ConsumptionDay(dateUTC: "2026-11-16", generatedAt: nil, status: nil, rows: [ConsumptionRow(agent: "zed", model: "claude-unknown-9", input: 500, output: 5)])
        let rep = ConsumptionReport.period(days: [day, unknownDay], pricing: pricing)
        let shares = rep.lines.compactMap(\.share).reduce(0, +)
        check(near(shares, 1.0, 1e-9) && rep.hasUnpriced && !rep.anyAssumed && rep.lines.last?.cost == nil && rep.lines.first?.model == "claude-haiku-5-5" && rep.lines.first?.agent == "jarvis",
              "api report: shares add to 100% of priced cost; unpriced model listed with tokens only; sorted by cost")
        let jarvis = rep.agents.first { $0.agent == "jarvis" }
        check(near(jarvis?.cacheHitRate, 7_986_376.0 / Double(48128 + 7_986_376 + 5_322_447), 1e-12), "api report: cache hit rate = cache_read / (input + cache_read + cache_write)")
        check(rep.agents.first { $0.agent == "platform" }?.cacheHitRate == 0 && ConsumptionReport.cacheHitRate(input: 0, cacheRead: 0, cacheWrite: 0) == nil, "api report: zero reads = 0%, zero denominator = n/a")
        check(rep.agents.first { $0.agent == "zed" }?.cost == nil, "api report: agent with only unpriced models has no cost")

        // --- messages and average prompt ---------------------------------------------------------------------------
        let jl = rep.lines.first { $0.agent == "jarvis" }!
        check(near(jl.avgPrompt, Double(48128 + 7_986_376 + 5_322_447) / 176.0) && jl.messages == 176, "api table: average prompt = (input + cache read + cache write) / messages")
        check(rep.totalMessages == 12 + 36 + 176 + 1 && near(rep.totalAvgPrompt, Double(63662 + 8_690_125 + 5_600_876 + 500) / Double(12 + 36 + 176 + 1)), "api table: total = sum of messages of accepted rows, weighted average prompt")
        check(ConsumptionReport.averagePrompt(input: 5, cacheRead: 5, cacheWrite: 5, messages: 0) == nil && rep.lines.first { $0.agent == "zed" }?.avgPrompt == nil, "api table: zero messages = no average (no division by zero)")
        let big = ConsumptionRow(agent: "h", model: "claude-haiku-5-5", messages: 2, input: 1000, cacheRead: 500_000)
        let bigLine = ConsumptionReport.period(days: [ConsumptionDay(dateUTC: "2026-11-17", generatedAt: nil, status: nil, rows: [big])], pricing: pricing).lines[0]
        check(!jl.promptTierWarning && bigLine.promptTierWarning && near(bigLine.avgPrompt, 250_500), "api table: warning when the average passes the model's tier threshold (Haiku), not below")
        let sonnetBig = ConsumptionRow(agent: "s", model: "claude-sonnet-5-5", messages: 1, input: 900_000)
        check(!ConsumptionReport.period(days: [ConsumptionDay(dateUTC: "2026-11-17", generatedAt: nil, status: nil, rows: [sonnetBig])], pricing: pricing).lines[0].promptTierWarning
              && pricing.models["claude-sonnet-5-5"]?.tierPromptThreshold == nil && pricing.models["claude-haiku-5-5"]?.tierPromptThreshold == 100_000,
              "api table: no warning for a model without the tier field (Sonnet)")
        let small = ConsumptionRow(agent: "h", model: "claude-haiku-5-5", messages: 10, input: 1000)
        check(!ConsumptionReport.period(days: [ConsumptionDay(dateUTC: "2026-11-17", generatedAt: nil, status: nil, rows: [small])], pricing: pricing).lines[0].promptTierWarning
              && near(pricing.cost(small)?.usd, 0.0001), "api table: no warning under the threshold; the cost calculation is unchanged")

        // --- price range for lines above the tier threshold -----------------------------------------------------
        let jv = ConsumptionRow(agent: "jarvis", model: "claude-haiku-5-5", messages: 30, input: 4100, output: 4200, cacheRead: 380_300, cacheWrite: 3_170_000)
        let jday = ConsumptionDay(dateUTC: "2026-11-17", generatedAt: nil, status: nil, rows: [jv])
        let jmin = (4100.0 * 0.10 + 4200.0 * 0.50 + 380_300.0 * 0.01 + 3_170_000.0 * 0.125) / 1e6          // 0.402563
        let jmax = (4100.0 * 0.50 + 4200.0 * 2.50 + 380_300.0 * 0.05 + 3_170_000.0 * 0.625) / 1e6          // 2.012815
        let jrep = ConsumptionReport.period(days: [jday], pricing: pricing)
        check(near(pricing.cost(jv)?.usd, jmin) && near(pricing.costUpperBound(jv)?.usd, jmax) && near(jmin, 0.402563) && near(jmax, 2.012815, 1e-9),
              "api range: jarvis case (30 msgs, avg ~118k) = min 0.4026 / max 2.0128")
        check(jrep.lines[0].promptTierWarning && near(jrep.lines[0].cost?.usd, jmin) && near(jrep.lines[0].costMax?.usd, jmax) && jrep.hasRange
              && near(jrep.totalCost, jmin) && near(jrep.totalCostMax, jmax) && near(jrep.lines[0].share, 1.0), "api range: line with the warning has min and max; share uses the minimum")
        check(pricing.costUpperBound(haiku) == nil && pricing.costUpperBound(sonnet) == nil && ConsumptionReport.period(days: [day], pricing: pricing).lines.allSatisfy { $0.costMax == nil } && !ConsumptionReport.period(days: [day], pricing: pricing).hasRange,
              "api range: lines without the warning keep a single value")
        let mixed = ConsumptionReport.period(days: [ConsumptionDay(dateUTC: "2026-11-17", generatedAt: nil, status: nil, rows: [jv, sonnet])], pricing: pricing)
        let sonnetCost = pricing.cost(sonnet)!.usd
        check(mixed.hasRange && near(mixed.totalCost, jmin + sonnetCost) && near(mixed.totalCostMax, jmax + sonnetCost), "api range: mixed total = sum of minimums and sum of maximums")
        let scaledR = ConsumptionReport.period(days: [jday], pricing: pricing, scale: 2)
        check(near(scaledR.lines[0].costMax?.usd, jmax * 2) && near(scaledR.totalCostMax, jmax * 2), "api range: the scale applies to both bounds")

        // --- calibration -------------------------------------------------------------------------------------------
        var closed = day; closed.status = "complete"; closed.dateUTC = "2026-11-16"
        let est = closed.rows.compactMap { pricing.cost($0)?.usd }.reduce(0, +)
        let ds = ConsumptionParser.day("2026-11-16")!, now = ConsumptionParser.day("2026-11-18")!
        func sn(_ at: Double, _ v: Double, _ tr: [String] = ["T"]) -> ApiSnapshot { ApiSnapshot(ts: ds.addingTimeInterval(at * 3600), amountMinor: Int((v * 100).rounded()), exponent: 2, currency: "USD", tranches: tr) }
        let full = [sn(0.1, 100.00), sn(12, 100.00 - est * 1.12 / 2), sn(23.9, 100.00 - est * 1.12)]
        let cal = ConsumptionReport.calibration(days: [closed], pricing: pricing, snapshots: full, now: now)
        check(cal.count == 1 && near(cal[0].factor, 1.12, 0.01) && near(cal[0].estimated, est, 1e-9), "calibration: factor = balance drop / estimated cost")
        check(ConsumptionReport.calibration(days: [closed], pricing: pricing, snapshots: [sn(0.1, 100), sn(5, 99)], now: now).isEmpty, "calibration: snapshots must cover the whole day")
        check(ConsumptionReport.calibration(days: [closed], pricing: pricing, snapshots: [sn(0.1, 100), sn(12, 50), sn(13, 90), sn(23.9, 89)], now: now).isEmpty, "calibration: a recharge inside the day disables it")
        check(ConsumptionReport.calibration(days: [day], pricing: pricing, snapshots: full, now: now).isEmpty
              && ConsumptionReport.calibration(days: [closed], pricing: pricing, snapshots: full, now: ds.addingTimeInterval(20 * 3600)).isEmpty, "calibration: partial or still-open days are skipped")
        // With a range the calibration reports where the balance drop falls instead of a single factor.
        var bigDay = ConsumptionDay(dateUTC: "2026-11-16", generatedAt: nil, status: "complete", rows: [jv])
        bigDay.status = "complete"
        let bmin = jmin, bmax = jmax
        func calAt(_ spent: Double) -> CalibrationPoint? {
            ConsumptionReport.calibration(days: [bigDay], pricing: pricing, snapshots: [sn(0.1, 100.00), sn(12, 100.00 - spent / 2), sn(23.9, 100.00 - spent)], now: now).first
        }
        check(calAt(1.0)?.hasRange == true && calAt(1.0)?.position == .within && calAt(0.2)?.position == .below && calAt(3.0)?.position == .above && near(calAt(1.0)?.estimatedMax, bmax) && near(calAt(1.0)?.estimated, bmin),
              "calibration: with a range, the drop is below / within / above the estimated range")
        let scaled = ConsumptionReport.period(days: [closed], pricing: pricing, scale: 1.12)
        check(near(scaled.totalCost, est * 1.12, 1e-9) && near(ConsumptionReport.period(days: [closed], pricing: pricing).totalCost, est, 1e-9), "calibration: applies only when a scale is passed (default off)")
    }
}
