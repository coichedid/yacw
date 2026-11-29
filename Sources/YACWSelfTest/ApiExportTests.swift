import Foundation
import YACWCore

/// Balance export: exact keys, nulls, failed read keeps balance and timestamp, file-name validation, collision with the
/// consumption pattern, throttle, immediate write on change, safe writing.
extension SelfTest {
    static func runApiExportChecks() throws {
        let t0 = Date(timeIntervalSince1970: 1_800_000_000)
        func snap(_ ago: TimeInterval, _ minor: Int) -> ApiSnapshot { ApiSnapshot(ts: t0.addingTimeInterval(-ago), amountMinor: minor, exponent: 2, currency: "USD") }
        func doc(_ st: ApiServiceState, now: Date = t0) -> ApiExportDocument {
            ApiExportDocument.make(state: st, report: ApiAnalysis.report(st.snapshots, now: now), staleAfter: 7200, now: now)
        }
        func obj(_ d: ApiExportDocument) -> [String: Any] { (try? JSONSerialization.jsonObject(with: d.jsonData())) as? [String: Any] ?? [:] }

        // --- serialization ----------------------------------------------------------------------------------------
        let good = ApiServiceState(snapshots: [snap(86400, 1500), snap(3600, 1337)])
        let g = doc(good), go = obj(g)
        check(Set(go.keys) == ApiExportDocument.keys && go.count == 9, "api export: exact set of exported keys")
        check((go["schema_version"] as? Int) == 1 && (go["state"] as? String) == "ok" && (go["currency"] as? String) == "USD", "api export: schema_version, state, currency")
        check(String(decoding: g.jsonData(), as: UTF8.self).contains("\"balance\" : 13.37"), "api export: balance is a short decimal in currency units (13.37)")
        check((go["generated_at"] as? String) == ApiDates.format(t0) && (go["balance_read_at"] as? String) == ApiDates.format(t0.addingTimeInterval(-3600)), "api export: UTC ISO-8601 stamps; balance_read_at = last successful read")
        check(near((go["burn_per_day_24h"] as? NSNumber)?.doubleValue, 1.63 / (82800.0 / 86400.0), 1e-5), "api export: burn rate = drop / elapsed time, per day, in currency units")
        check(g.daysToZero != nil && g.daysToZero! > 0, "api export: days_to_zero from the report's forecast")
        let text = String(decoding: g.jsonData(), as: UTF8.self)
        check(!text.contains("http") && !text.contains("tranche") && !text.contains("org"), "api export: no urls, tranche or organization data in the file")

        // nulls: nothing ever read, nothing is invented
        let none = doc(ApiServiceState(snapshots: [], failure: .sessionExpired("x"))), no = obj(none)
        check(Set(no.keys) == ApiExportDocument.keys && no["balance"] is NSNull && no["currency"] is NSNull && no["balance_read_at"] is NSNull
              && no["burn_per_day_24h"] is NSNull && no["burn_per_day_7d"] is NSNull && no["days_to_zero"] is NSNull && (no["state"] as? String) == "session_expired",
              "api export: no reading -> nulls (balance never 0), state session_expired")
        check((obj(doc(ApiServiceState()))["state"] as? String) == "awaiting_first_read", "api export: source on, nothing read yet = awaiting_first_read")

        // failed read keeps the balance and its original timestamp; generated_at moves, balance_read_at does not
        let later = t0.addingTimeInterval(600)
        let failed = doc(ApiServiceState(snapshots: good.snapshots, failure: .offline), now: later), fo = obj(failed)
        check(near((fo["balance"] as? NSNumber)?.doubleValue, 13.37) && (fo["balance_read_at"] as? String) == ApiDates.format(t0.addingTimeInterval(-3600))
              && (fo["generated_at"] as? String) == ApiDates.format(later) && (fo["state"] as? String) == "offline",
              "api export: failed read keeps the last balance and its original balance_read_at, updates state and generated_at")

        // state mapping
        func st(_ f: ProviderError?, _ snaps: [ApiSnapshot] = good.snapshots) -> String { doc(ApiServiceState(snapshots: snaps, failure: f)).state.rawValue }
        check(st(.sessionExpired("x")) == "session_expired" && st(.endpointChanged("x")) == "endpoint_changed" && st(.offline) == "offline"
              && st(.http(500)) == "http_error" && st(.message("x")) == "error" && st(.missingState) == "error" && st(nil) == "ok",
              "api export: failure -> state mapping")
        check(st(nil, [snap(86400, 1500), snap(3600, 1500)]) == "no_consumption" && st(nil, [snap(60, 1500)]) == "insufficient_data",
              "api export: no_consumption and insufficient_data")
        check(doc(good, now: t0.addingTimeInterval(7200)).state == .stale, "api export: last read older than 3 intervals without a failure = stale")
        check(Set(ApiExportState.allCases.map(\.rawValue)).count == 10, "api export: 10 distinct state values")

        // --- file name validation ---------------------------------------------------------------------------------
        func v(_ n: String, dir: String = "/tmp/x-out", cdir: String = "/tmp/x-cons", pat: String = "consumption_*.md") -> ApiExportNameIssue? {
            ApiExport.validate(fileName: n, exportDir: dir, consumptionDir: cdir, consumptionPattern: pat)
        }
        check(v("yacw_balance.md") == nil && v("Saldo.MD") == nil && v("a b.md") == nil, "api export name: valid names")
        check(v("") == .empty && v("   ") == .empty && v(".") == .reservedName && v("..") == .reservedName, "api export name: empty, '.' and '..' rejected")
        check(v("a/b.md") == .hasSeparator && v("../x.md") == .hasSeparator && v("a\\b.md") == .hasSeparator && v("a:b.md") == .hasSeparator, "api export name: path separators rejected")
        check(v("*.md") == .hasWildcard && v("a?.md") == .hasWildcard && v("a[1].md") == .hasWildcard, "api export name: wildcards rejected")
        check(v("balance.json") == .notMarkdown && v("balance") == .notMarkdown && v(".md") == .notMarkdown && v("x.md.txt") == .notMarkdown, "api export name: must end in .md")
        check(v(" x.md") == .controlCharacter && v("x\n.md") == .controlCharacter && v(String(repeating: "a", count: 260) + ".md") == .tooLong, "api export name: control characters, edges and length")
        // collision with the consumption pattern (only when it is the same folder)
        check(v("consumption_2026.md", dir: "/tmp/x-same", cdir: "/tmp/x-same") == .collidesWithConsumption, "api export name: matches the consumption pattern in the same folder = rejected")
        check(v("consumption_2026.md", dir: "/tmp/x-same/", cdir: "/tmp/x-same/../x-same") == .collidesWithConsumption, "api export name: same folder is detected after normalizing the path")
        check(v("consumption_2026.md", dir: "/tmp/x-a", cdir: "/tmp/x-b") == nil && v("yacw_balance.md", dir: "/tmp/x-same", cdir: "/tmp/x-same") == nil, "api export name: different folder or non-matching name is fine")
        check(v("yacw_balance.md", dir: "/tmp/x-same", cdir: "/tmp/x-same", pat: "*.md") == .collidesWithConsumption, "api export name: re-validation catches a broadened consumption pattern")
        check(v("yacw_balance.md", dir: "/tmp/x-same", cdir: "", pat: "*.md") == nil, "api export name: no consumption folder = no collision")

        // --- throttle / write decision ----------------------------------------------------------------------------
        var tr = ApiExportTracker()
        check(tr.shouldWrite(g, settingsChanged: false, now: t0), "api export throttle: first evaluation writes")
        tr.recordWrite(g, at: t0)
        let sameLater = doc(good, now: t0.addingTimeInterval(300))      // only generated_at / burn move
        check(!tr.shouldWrite(sameLater, settingsChanged: false, now: t0.addingTimeInterval(300)), "api export throttle: unchanged balance and state within 15 min = no write")
        check(!tr.shouldWrite(sameLater, settingsChanged: false, now: t0.addingTimeInterval(899)), "api export throttle: still no write at 14:59")
        check(tr.shouldWrite(sameLater, settingsChanged: false, now: t0.addingTimeInterval(900)), "api export throttle: write at 15 min")
        check(tr.shouldWrite(sameLater, settingsChanged: true, now: t0.addingTimeInterval(1)), "api export throttle: a settings change writes at once")
        let spent = ApiServiceState(snapshots: good.snapshots + [snap(0, 1300)])
        check(tr.shouldWrite(doc(spent, now: t0.addingTimeInterval(10)), settingsChanged: false, now: t0.addingTimeInterval(10)), "api export throttle: balance change writes at once")
        check(tr.shouldWrite(doc(ApiServiceState(snapshots: good.snapshots, failure: .offline), now: t0.addingTimeInterval(10)), settingsChanged: false, now: t0.addingTimeInterval(10)), "api export throttle: state change writes at once")
        check(tr.shouldWrite(sameLater, settingsChanged: false, now: t0.addingTimeInterval(-5)), "api export throttle: a clock moved backwards does not freeze the export")

        // --- writing ----------------------------------------------------------------------------------------------
        let dir = tmpDir("export"), fm = FileManager.default
        let payload = g.jsonData()
        check(ApiExport.write(payload, dir: dir.path, fileName: "yacw_balance.md") == nil && (try? Data(contentsOf: dir.appendingPathComponent("yacw_balance.md"))) == payload, "api export write: writes the file")
        let payload2 = failed.jsonData()
        check(ApiExport.write(payload2, dir: dir.path, fileName: "yacw_balance.md") == nil && (try? Data(contentsOf: dir.appendingPathComponent("yacw_balance.md"))) == payload2, "api export write: overwrites atomically")
        check((try? fm.contentsOfDirectory(atPath: dir.path))?.sorted() == ["yacw_balance.md"], "api export write: no temporary file left behind")
        check(ApiExport.write(payload, dir: dir.appendingPathComponent("missing").path, fileName: "x.md") == .folderMissing
              && !fm.fileExists(atPath: dir.appendingPathComponent("missing").path), "api export write: missing folder is not created")
        try? fm.createDirectory(at: dir.appendingPathComponent("sub.md"), withIntermediateDirectories: false)
        check(ApiExport.write(payload, dir: dir.path, fileName: "sub.md") == .targetIsDirectory, "api export write: a directory as target is refused")
        let victim = dir.appendingPathComponent("victim.txt"); try? Data("keep".utf8).write(to: victim)
        try? fm.createSymbolicLink(at: dir.appendingPathComponent("link.md"), withDestinationURL: victim)
        check(ApiExport.write(payload, dir: dir.path, fileName: "link.md") == .targetIsSymlink && (try? String(contentsOf: victim, encoding: .utf8)) == "keep", "api export write: a symlink as target is refused and not followed")
        check(ApiExport.write(payload, dir: dir.path, fileName: "../escape.md") == .failed && !fm.fileExists(atPath: dir.deletingLastPathComponent().appendingPathComponent("escape.md").path), "api export write: a path in the name is refused")
        check(ApiExport.write(payload, dir: "", fileName: "x.md") == .folderMissing, "api export write: empty folder = nothing written")
        check(ApiExportWriteError.failed.message.contains("/") == false && ApiExportWriteError.folderMissing.message.contains("/") == false, "api export write: error texts carry no path")

        // The consumption reader must never pick the export up: it is not a consumption file.
        if case .ok = ConsumptionParser.parse(payload) { check(false, "api export: consumption reader must not accept the export") } else { check(true, "api export: consumption reader does not accept the export as a day") }
        // The committed sample has the same keys as the generator.
        let sample = try Data(contentsOf: repoSamples.appendingPathComponent("yacw-balance.example.md"))
        let so = (try? JSONSerialization.jsonObject(with: sample)) as? [String: Any] ?? [:]
        check(Set(so.keys) == ApiExportDocument.keys && (so["schema_version"] as? Int) == 1, "api export: docs/samples/yacw-balance.example.md has exactly the exported keys")
    }
}
