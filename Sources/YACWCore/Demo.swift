import Foundation

/// 100% synthetic data for `--demo` (public screenshots): fictional limits, balance, projects and sessions.
/// Nothing here reads `~/.claude`, the desktop app folders, the history database or the network.
public enum DemoData {
    public struct Bundle: Sendable {
        public var state: MeterState
        public var meta: [String: SessionMeta]
        public var credits: CreditsState
    }

    public static func make(pricing: PricingTable, now: Date = Date()) -> Bundle {
        var seed: UInt64 = 42
        func rnd(_ n: Int) -> Int { seed = seed &* 6364136223846793005 &+ 1442695040888963407; return Int((seed >> 33) % UInt64(n)) }
        let projects = ["/Users/demo/projects/acme-api", "/Users/demo/projects/weather-bot", "/Users/demo/projects/dotfiles"]
        let models = ["claude-opus-5-5", "claude-sonnet-5-5", "claude-haiku-5-5"]
        let titles = ["Refactor billing module", "Weekly report draft", "Fix flaky integration test", "Plan release notes", "Summarize research papers", "Migrate config to TOML"]
        var records: [UsageRecord] = []
        var meta: [String: SessionMeta] = [:]
        let cal = Calendar.current
        var n = 0
        for day in 0..<30 {
            let dayStart = cal.startOfDay(for: now.addingTimeInterval(-Double(day) * 86_400))
            for _ in 0..<(1 + rnd(3)) {
                n += 1
                let sid = "demo-\(n)"
                let kind = rnd(5)                                   // 0 = Cowork, 1 = Code (app), else CLI
                var t = dayStart.addingTimeInterval(Double(9 + rnd(9)) * 3600 + Double(rnd(50)) * 60)
                let cwd = kind == 0 ? "/sessions/demo" : projects[rnd(projects.count)]
                let model = models[rnd(models.count)]
                if kind == 0 { meta[sid] = SessionMeta(title: titles[rnd(titles.count)], origin: .cowork) }
                if kind == 1 { meta[sid] = SessionMeta(title: titles[rnd(titles.count)], origin: .codeDesktop) }
                for i in 0..<(8 + rnd(40)) {
                    t = t.addingTimeInterval(Double(60 + rnd(180)))
                    guard t < now else { break }
                    var r = UsageRecord(sessionId: sid, messageId: "m\(n)-\(i)", requestId: "r\(n)-\(i)", timestamp: t, cwd: cwd, model: model,
                                        usage: TokenUsage(input: 3 + rnd(30), output: 400 + rnd(3000), cacheRead: 20_000 + rnd(130_000),
                                                          cacheWrite: 1_000 + rnd(9_000)))
                    r.origin = kind == 0 ? .cowork : .code
                    records.append(r)
                }
            }
        }

        var st = MeterState()
        var snap = UsageSnapshot(source: .usageEndpoint, fetchedAt: now,
                                 fiveHour: LimitWindow(kind: .fiveHour, usedPercent: 64, resetsAt: now.addingTimeInterval(2 * 3600 + 10 * 60)),
                                 sevenDay: LimitWindow(kind: .sevenDay, usedPercent: 23, resetsAt: now.addingTimeInterval(4 * 86_400 + 3 * 3600)),
                                 extraUsage: ExtraUsage(currency: "USD", used: 42.50))
        snap.breakdown = [BreakdownRow(key: "claude_code", name: "Claude Code", percent: 35), BreakdownRow(key: "chat", name: "Chats", percent: 20),
                          BreakdownRow(key: "cowork", name: "Cowork", percent: 40), BreakdownRow(key: "other", name: "Other", percent: 5)]
        st.snapshot = snap
        st.status = .ok(.usageEndpoint); st.endpoint = .active(lastSuccess: now); st.updatedAt = now
        st.projection5h = .ready(Projection(ratePerHour: 18.5, exhaustsAt: now.addingTimeInterval(115 * 60), warn: true))
        st.projection7d = .ready(Projection(ratePerHour: 0.6, exhaustsAt: nil))
        st.records = records
        st.sessions = Aggregation.sessions(from: records, pricing: pricing, meta: meta)
        return Bundle(state: st, meta: meta,
                      credits: CreditsState(balance: CreditBalance(currency: "USD", amount: 25.00, fetchedAt: now)))
    }
}

extension DemoData {
    /// Synthetic balance history for the API source in demo mode: a recharge 5 days ago, then ~US$ 2.40/day, ending at US$ 12.00 (~5 days: "attention" tone).
    public static func apiSnapshots(now: Date = Date()) -> [ApiSnapshot] {
        var out: [ApiSnapshot] = []
        let start = now.addingTimeInterval(-5 * 86400)
        let sigs = ["2026-01-01T00:00:00Z|2400"]
        for i in 0...40 {
            let t = start.addingTimeInterval(Double(i) * 3 * 3600)
            out.append(ApiSnapshot(ts: t, amountMinor: 2400 - i * 30, exponent: 2, currency: "USD", tranches: sigs,
                                   nextExpiresAt: now.addingTimeInterval(300 * 86400)))
        }
        return out
    }
}

extension DemoData {
    /// Synthetic OpenClaw-style consumption for the last two UTC days (demo mode only).
    public static func consumptionDays(now: Date = Date()) -> [ConsumptionDay] {
        let f = ISO8601DateFormatter(); f.formatOptions = [.withFullDate]; f.timeZone = TimeZone(identifier: "UTC")
        func rows(_ k: Double) -> [ConsumptionRow] { [
            ConsumptionRow(agent: "agent-a", model: "claude-sonnet-5-5", messages: Int(30 * k), input: Int(12_000 * k), output: Int(9_000 * k), cacheRead: Int(600_000 * k), cacheWrite: Int(200_000 * k)),
            ConsumptionRow(agent: "agent-a", model: "claude-haiku-5-5", messages: Int(10 * k), input: Int(1_500 * k), output: Int(3_500 * k), cacheRead: Int(40_000 * k), cacheWrite: Int(45_000 * k)),
            ConsumptionRow(agent: "agent-b", model: "claude-haiku-5-5", messages: Int(170 * k), input: Int(48_000 * k), output: Int(70_000 * k), cacheRead: Int(8_000_000 * k), cacheWrite: Int(5_300_000 * k)),
            ConsumptionRow(agent: "agent-c", model: "claude-demo-unpriced", messages: 3, input: 1_000, output: 400)] }
        return [ConsumptionDay(dateUTC: f.string(from: now), generatedAt: now.addingTimeInterval(-600), status: "partial", rows: rows(1)),
                ConsumptionDay(dateUTC: f.string(from: now.addingTimeInterval(-86400)), generatedAt: now.addingTimeInterval(-86400 + 600), status: "complete", rows: rows(1.4))]
    }
}
