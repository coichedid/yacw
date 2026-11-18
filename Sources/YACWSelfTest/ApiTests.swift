import Foundation
import YACWCore

/// Phase A checks: API balance decoder, snapshot store, segments / pace / forecast, bar rotation and alert.
extension SelfTest {
    static var repoSamples: URL {
        URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("docs/samples")
    }

    static func syncBlock<T: Sendable>(_ f: @escaping @Sendable () async -> T) -> T {
        let box = GBox<T>(); let sem = DispatchSemaphore(value: 0)
        Task.detached { box.v = await f(); sem.signal() }
        sem.wait(); return box.v!
    }

    static func tmpDir(_ name: String) -> URL {
        let u = FileManager.default.temporaryDirectory.appendingPathComponent("yacw-selftest-\(name)-\(UUID().uuidString.prefix(8))")
        try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true); return u
    }

    static func runApiChecks() throws {
        func nbsp(_ s: String) -> String { s.replacingOccurrences(of: "\u{00A0}", with: " ").replacingOccurrences(of: "\u{202F}", with: " ") }
        // --- decoder -----------------------------------------------------------------------------------------------
        let sample = try Data(contentsOf: repoSamples.appendingPathComponent("anthropic-prepaid-credits.sanitized.json"))
        let r = try ApiBalanceDecoder.decode(sample)
        check(r.amountMinor == 1337 && r.exponent == 2 && r.currency == "USD" && near(r.value, 13.37), "api decoder: sample = 13.37 USD from balance.credits (not the tranche's 13.36)")
        check(r.tranches == ["2026-11-13T17:23:32Z|2000"], "api decoder: tranche signature = granted_at|granted amount, no tranche id")
        check(r.nextExpiresAt == ApiDates.parse("2027-11-14T00:00:00Z"), "api decoder: next_expires_at")
        let fb = try ApiBalanceDecoder.decode(Data(#"{"amount":1337,"currency":"USD","balance":{"money":null,"credits":null},"tranches":null}"#.utf8))
        check(near(fb.value, 13.37) && fb.exponent == 2 && fb.tranches.isEmpty && fb.nextExpiresAt == nil, "api decoder: falls back to amount (exponent 2); null tranches tolerated")
        let ex3 = try ApiBalanceDecoder.decode(Data(#"{"currency":"USD","balance":{"credits":{"amount_minor":13370,"exponent":3}}}"#.utf8))
        check(near(ex3.value, 13.37), "api decoder: honors the response exponent")
        let odd = try ApiBalanceDecoder.decode(Data(#"{"amount":500,"currency":"USD","balance":{"credits":{"amount_minor":"x","exponent":2}},"tranches":[{"granted_at":null},"junk",{"granted_at":"2026-01-01T00:00:00Z","granted_amount_minor_units":100}],"next_expires_at":5}"#.utf8))
        check(odd.amountMinor == 500 && odd.tranches == ["2026-01-01T00:00:00Z|100"] && odd.nextExpiresAt == nil, "api decoder: malformed pieces are skipped without crash")
        func apiRejects(_ s: String) -> Bool {
            do { _ = try ApiBalanceDecoder.decode(Data(s.utf8)); return false } catch ProviderError.endpointChanged { return true } catch { return false }
        }
        check(apiRejects("[1,2]") && apiRejects("not json") && apiRejects("{}") && apiRejects(#"{"amount":"13"}"#) && apiRejects(#"{"amount":1337}"#) && apiRejects(#"{"amount":-5,"currency":"USD"}"#),
              "api decoder: unexpected responses = endpoint changed")

        // --- endpoint / org id -------------------------------------------------------------------------------------
        let u = ApiEndpoint.creditsURL(orgId: " 00000000-0000-4000-8000-000000000000 ")
        check(u?.absoluteString == "https://platform.claude.com/api/organizations/00000000-0000-4000-8000-000000000000/prepaid/credits" && u.map(ApiEndpoint.validate) == true, "api endpoint: built from the org id, host platform.claude.com only")
        check(ApiEndpoint.creditsURL(orgId: "a/../b") == nil && ApiEndpoint.creditsURL(orgId: "") == nil && ApiEndpoint.creditsURL(orgId: "a?x=1") == nil
              && !ApiEndpoint.validate(URL(string: "https://claude.ai/api/organizations/x/prepaid/credits")!), "api endpoint: bad org ids and other hosts are rejected")

        // --- snapshot store ----------------------------------------------------------------------------------------
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let dir = tmpDir("api"); defer { try? FileManager.default.removeItem(at: dir) }
        let store = ApiSnapshotStore(url: dir.appendingPathComponent("api/balance.jsonl"))
        try store.append(ApiSnapshot(r, at: now.addingTimeInterval(-100 * 86400)))
        try store.append(ApiSnapshot(r, at: now.addingTimeInterval(-3600)))
        let raw = try String(contentsOf: store.url, encoding: .utf8)
        check(raw.split(separator: "\n").count == 2 && raw.contains("\"amount_minor\":1337") && raw.contains("\"ts\":\"") && !raw.contains("tranche-id") && !raw.lowercased().contains("org"), "api store: one JSON line per reading, no ids")
        check(store.prune(now: now) == 1 && store.load().count == 1, "api store: 90-day retention drops old lines")
        if let h = try? FileHandle(forWritingTo: store.url) { h.seekToEndOfFile(); h.write(Data("garbage\n".utf8)); try? h.close() }
        check(store.load().count == 1, "api store: malformed line skipped")

        // --- segments, pace, forecast ------------------------------------------------------------------------------
        func snap(_ hoursAgo: Double, _ minor: Int, _ tr: [String] = ["T1"], exp: Date? = nil) -> ApiSnapshot {
            ApiSnapshot(ts: now.addingTimeInterval(-hoursAgo * 3600), amountMinor: minor, exponent: 2, currency: "USD", tranches: tr, nextExpiresAt: exp)
        }
        // Burn of 100 cents per day, no recharge.
        var lin: [ApiSnapshot] = []
        for h in stride(from: 48.0, through: 0, by: -6) { lin.append(snap(h, 1337 + Int(h / 24 * 100))) }   // 100 cents/day
        let rep = ApiAnalysis.report(lin, now: now)
        check(rep.condition == .ok && near(rep.ratePerDay, 1.0, 1e-6) && rep.basis == .hours24 && near(rep.spent(.hours24), 1.0, 1e-6) && near(rep.spent(.days7), 2.0, 1e-6),
              "api pace: US$/day from first/last snapshot in the 24 h and 7 d windows")
        check(near(rep.daysLeft, 13.37, 1e-6) && abs((rep.depletionDate ?? .distantPast).timeIntervalSince(now.addingTimeInterval(13.37 * 86400))) < 1 && !rep.expiresBeforeDepletion, "api forecast: days = balance / rate, with estimated date")
        let exp = ApiAnalysis.report(lin.map { var s = $0; s.nextExpiresAt = now.addingTimeInterval(5 * 86400); return s }, now: now)
        check(exp.expiresBeforeDepletion, "api forecast: expiry before depletion is flagged")

        // Recharge: balance rises, the pace never crosses it.
        var rech = lin.filter { $0.ts < now.addingTimeInterval(-12 * 3600) }          // old, burning 100/day
        rech.append(snap(11, 3300, ["T1"]))                                           // balance rose
        rech.append(snap(5, 3250, ["T1"])); rech.append(snap(0, 3200, ["T1"]))        // 50 cents / 5 h afterwards
        let rr = ApiAnalysis.report(rech, now: now)
        check(rr.recharges.count == 1 && rr.recharges[0].reason == .balanceRose, "api recharge: a balance rise opens a new segment")
        check(rr.pace24 == .rate(perDay: 1.0 / 39600.0 * 86400, spent: 1.0, over: 39600), "api recharge: the pace uses only the segment after the recharge")
        let trs = [snap(10, 1000, ["T1"]), snap(6, 900, ["T1", "T2"]), snap(0, 800, ["T1", "T2"])]
        check(ApiAnalysis.segments(trs).recharges.map(\.reason) == [.newTranche] && (ApiAnalysis.segments(trs).segments.last?.count ?? 0) == 2,
              "api recharge: a new tranche signature opens a new segment even though the balance fell")
        // A tranche that merely disappears (expired) is not a recharge.
        check(ApiAnalysis.segments([snap(10, 1000, ["T1", "T2"]), snap(0, 900, ["T2"])]).recharges.isEmpty, "api recharge: a tranche dropping out is not a recharge")

        // Insufficient / no consumption.
        check(ApiAnalysis.report([], now: now).condition == .noData, "api state: no data")
        check(ApiAnalysis.report([snap(0, 1337)], now: now).condition == .insufficient, "api state: one snapshot = insufficient data")
        check(ApiAnalysis.report([snap(0.5, 1337), snap(0, 1330)], now: now).condition == .insufficient, "api state: under 1 h apart = insufficient data")
        let flat = ApiAnalysis.report([snap(5, 1337), snap(2, 1337), snap(0, 1337)], now: now)
        check(flat.condition == .noConsumption && flat.daysLeft == nil && flat.spent(.hours24) == 0, "api state: no drop = no consumption (no forecast)")
        // 24 h drop under 3 cents prefers the 7-day window.
        let prefer7 = ApiAnalysis.report([snap(100, 1500), snap(50, 1400), snap(10, 1338), snap(0, 1337)], now: now)
        check(prefer7.basis == .days7 && near(prefer7.ratePerDay, 1.63 / (100 / 24.0), 1e-6), "api forecast: 7-day window preferred when 24 h dropped under 3 cents")
        check(near(ApiAnalysis.report([snap(20, 1400), snap(0, 1337)], now: now).ratePerDay, 0.63 / 20 * 24, 1e-6)
              && ApiAnalysis.report([snap(20, 1400), snap(0, 1337)], now: now).basis == .hours24, "api forecast: 24 h window when it dropped 3 cents or more")

        // --- service -----------------------------------------------------------------------------------------------
        let calls = GBox<Int>(); calls.v = 0
        let ok = GBox<Bool>(); ok.v = true
        let sdir = tmpDir("svc"); defer { try? FileManager.default.removeItem(at: sdir) }
        let svc = ApiBalanceService(store: ApiSnapshotStore(url: sdir.appendingPathComponent("b.jsonl")), interval: 1, now: now) {
            calls.v! += 1; if ok.v! { return sample }; throw ProviderError.sessionExpired("HTTP 401")
        }
        _ = syncBlock { await svc.refresh(force: false, now: now) }
        _ = syncBlock { await svc.refresh(force: false, now: now.addingTimeInterval(45)) }
        check(calls.v == 1, "api service: the interval is clamped to a 1 min minimum (1 s requested)")
        _ = syncBlock { await svc.refresh(force: false, now: now.addingTimeInterval(61)) }
        check(calls.v == 2, "api service: reads again after the interval")
        _ = syncBlock { await svc.refresh(force: true, now: now.addingTimeInterval(70)) }
        check(calls.v == 2, "api service: forced read still respects the 30 s minimum")
        ok.v = false
        let failed = syncBlock { await svc.refresh(force: true, now: now.addingTimeInterval(200)) }
        check(failed.failure == .sessionExpired("HTTP 401") && failed.snapshots.count == 2 && near(failed.snapshots.last?.value, 13.37), "api service: failure keeps the last balance (never zeroed)")
        check(ApiSnapshotStore(url: sdir.appendingPathComponent("b.jsonl")).load().count == 2, "api service: each good reading appended to the history")
        let changed = ApiBalanceService(store: nil, now: now) { Data("{}".utf8) }
        check(syncBlock { await changed.refresh(force: true, now: now) }.failure.map { if case .endpointChanged = $0 { return true } else { return false } } == true, "api service: unexpected response = endpoint changed")

        // --- bar rotation and alert --------------------------------------------------------------------------------
        let t0 = Date(timeIntervalSince1970: 1_800_000_000)   // multiple of 12 s: slot parity at 6 s
        func v(_ dt: Double, pin: BarPin = .auto, avail: Bool = true, alert: Bool = false) -> BarView {
            ApiBar.view(now: t0.addingTimeInterval(dt), interval: 6, pin: pin, apiAvailable: avail, alertActive: alert)
        }
        check(v(0) == .claude && v(6) == .api && v(12) == .claude && v(11.9) == .api, "bar: alternates every interval")
        check(v(6, pin: .claude) == .claude && v(0, pin: .api) == .api, "bar: pin fixes one view")
        check(v(6, avail: false) == .claude && v(0, avail: true, alert: true) == .api && v(0, pin: .claude, alert: true) == .claude, "bar: no API data = Claude view; alert pins API in auto mode only")
        check(ApiBar.alert(rep, days: 20, balance: 0) && !ApiBar.alert(rep, days: 3, balance: 5) && ApiBar.alert(rep, days: 3, balance: 20) && !ApiBar.alert(rep, days: 0, balance: 0), "bar alert: forecast under N days or balance under limit; 0 disables")
        // --- tone and menu bar prefix --------------------------------------------------------------------------------
        let lim = ApiToneLimits()
        func rp(_ bal: Int, days: Double?) -> ApiReport { var x = ApiReport(latest: snap(0, bal)); x.daysLeft = days; return x }
        check(ApiBar.tone(rp(2000, days: 20), stale: false, limits: lim) == .ok, "tone: healthy = ok")
        check(ApiBar.tone(rp(2000, days: 5), stale: false, limits: lim) == .attention && ApiBar.tone(rp(800, days: 20), stale: false, limits: lim) == .attention, "tone: forecast < 7 d or balance < 10 = attention")
        check(ApiBar.tone(rp(2000, days: 2), stale: false, limits: lim) == .critical && ApiBar.tone(rp(400, days: 20), stale: false, limits: lim) == .critical, "tone: forecast < 3 d or balance < 5 = critical")
        check(ApiBar.tone(rp(2000, days: 2), stale: false, limits: ApiToneLimits(criticalDays: 0)) == .attention
              && ApiBar.tone(rp(400, days: 20), stale: false, limits: ApiToneLimits(criticalBalance: 0)) == .attention, "tone: a critical limit of 0 disables that rule")
        check(ApiBar.tone(rp(2000, days: 20), stale: true, limits: lim) == .neutral && ApiBar.tone(rp(100, days: 1), stale: true, limits: lim) == .neutral, "tone: stale balance / failed read = neutral, never green")
        check(ApiBar.tone(rp(2000, days: nil), stale: false, limits: lim) == .neutral && ApiBar.tone(flat, stale: false, limits: lim) == .neutral && ApiBar.tone(ApiReport(), stale: false, limits: lim) == .neutral,
              "tone: insufficient data / no consumption / no data = neutral")
        check(ApiBar.prefix(view: .api, showPrefix: true, claudeName: "YACW") == "API " && ApiBar.prefix(view: .claude, showPrefix: true, claudeName: "YACW") == "YACW "
              && ApiBar.prefix(view: .claude, showPrefix: true, claudeName: "Claude") == "Claude " && ApiBar.prefix(view: .api, showPrefix: false, claudeName: "Claude") == ""
              && ApiBar.prefix(view: .claude, showPrefix: false, claudeName: "Claude") == "", "bar prefix: API view always \"API\", Claude view keeps its name, hidden when off")
        var seven = ApiReport(latest: snap(0, 1200)); seven.daysLeft = 7.2
        let withP = ApiBar.apiParts(seven, stale: false, tone: .ok, showPrefix: true), noP = ApiBar.apiParts(seven, stale: false, tone: .ok, showPrefix: false)
        check(nbsp(withP.map(\.text).joined()) == "API US$ 12,00 · ~7d" && withP[0].tone == nil && withP[1].tone == .ok && nbsp(noP.map(\.text).joined()) == "US$ 12,00 · ~7d" && noP.count == 1,
              "bar parts: API view with and without prefix")
        var eight = ApiReport(latest: snap(0, 1337)); eight.daysLeft = 8.2
        check(nbsp(ApiBar.text(eight, stale: false)) == "US$ 13,37 · ~8d", "bar text: \"US$ 13,37 · ~8d\"")
        check(ApiBar.text(flat, stale: true).hasSuffix("· — ⚠") && nbsp(ApiBar.text(ApiReport(latest: snap(0, 1337)), stale: false)) == "US$ 13,37", "bar text: no consumption, stale marker, no suffix without forecast")
    }
}
